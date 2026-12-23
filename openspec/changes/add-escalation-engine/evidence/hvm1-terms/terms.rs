// POC: evaluates terms.hvm (one term per line) in one process.
// usage: terms <terms.hvm> <times.out> <forms.out> <tids> <kinds> <heap cells log2> <seconds per term>
use hvm1::language::{rulebook, syntax};
use hvm1::runtime::{self, *};
use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;
use std::io::Write as _;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering::Relaxed};
use std::time::Instant;

static STARTED: AtomicU64 = AtomicU64::new(u64::MAX);

struct Reader<'a> { prog: Option<&'a Program>, heap: &'a Heap, levels: HashMap<u64, u32>, sides: HashMap<u64, Vec<u64>>, depth: u32, out: String }
impl<'a> Reader<'a> {
  // With `prog`, reduces each part only when it reads it, as our normalizer's `quote` does.
  fn at(&mut self, t: Ptr, i: u64) -> Result<(), &'static str> {
    if let Some(prog) = self.prog { reduce_here(self.heap, prog, get_loc(t, i), false); }
    self.read(load_arg(self.heap, t, i))
  }
  fn read(&mut self, t: Ptr) -> Result<(), &'static str> {
    if self.out.len() > 200_000_000 { return Err("too long"); }
    match get_tag(t) {
      VAR => match self.levels.get(&get_loc(t, 0)) { Some(l) => { write!(self.out, "v{}", l).unwrap(); } None => return Err("free variable") },
      LAM => {
        self.out.push('\\');
        let old = self.levels.insert(get_loc(t, 0), self.depth);
        self.depth += 1;
        self.at(t, 1)?;
        self.depth -= 1;
        match old { Some(o) => { self.levels.insert(get_loc(t, 0), o); } None => { self.levels.remove(&get_loc(t, 0)); } }
      }
      APP => { self.out.push('('); self.two(t)?; }
      OP2 => { self.out.push_str(match get_ext(t) { ADD => "(+ ", SUB => "(- ", MUL => "(* ", _ => return Err("operation") }); self.two(t)?; }
      DP0 | DP1 => {
        let col = get_ext(t);
        self.sides.entry(col).or_default().push(get_tag(t) - DP0);
        self.at(t, 2)?;
        self.sides.get_mut(&col).unwrap().pop();
      }
      SUP => {
        let col = get_ext(t);
        let side = match self.sides.get_mut(&col).and_then(|s| s.pop()) { Some(s) => s, None => return Err("superposition in the normal form") };
        self.at(t, side)?;
        self.sides.get_mut(&col).unwrap().push(side);
      }
      CTR if get_ext(t) == app::REC => return self.at(t, 0),
      CTR => write!(self.out, "S{}", get_ext(t) - 2000).unwrap(),
      U60 => write!(self.out, "{}", get_num(t)).unwrap(),
      _ => return Err("odd node"),
    }
    Ok(())
  }
  fn two(&mut self, t: Ptr) -> Result<(), &'static str> {
    self.at(t, 0)?;
    self.out.push(' ');
    self.at(t, 1)?;
    self.out.push(')');
    Ok(())
  }
}

// `reduce` without starting a thread for each call, which HVM1 does even for one.
fn reduce_here(heap: &Heap, prog: &Program, root: u64, full: bool) {
  let stop = &AtomicUsize::new(1);
  let barr = &Barrier::new(1);
  let locs = &[AtomicU64::new(u64::MAX)];
  reducer(heap, prog, &[0], stop, barr, locs, root, 0, full, false);
}
fn normalize_here(heap: &Heap, prog: &Program, root: u64) {
  let mut cost = get_cost(heap);
  loop { reduce_here(heap, prog, root, true); let new = get_cost(heap); if new == cost { break; } cost = new; }
}

fn clear(heap: &Heap) {
  for l in heap.lvar.iter() {
    let a = l.amin.load(Relaxed);
    // The allocator may have wrapped around after this many rewrites.
    let n = if l.cost.load(Relaxed) * 9 > l.amax.load(Relaxed) - a { l.amax.load(Relaxed) } else { l.next.load(Relaxed) };
    for i in a..n { heap.node[i as usize].store(0, Relaxed); }
    l.next.store(a, Relaxed);
    l.cost.store(0, Relaxed);
  }
  heap.lvar[0].dups.store(0, Relaxed);
}

fn run() {
  let a: Vec<String> = std::env::args().collect();
  let text = std::fs::read_to_string(&a[1]).unwrap();
  let tids: usize = a[4].parse().unwrap();
  let seconds: u64 = a[7].parse().unwrap();
  let done: HashSet<String> = std::fs::read_to_string(&a[2]).unwrap_or_default().lines().map(|l| l.split('\t').next().unwrap().to_string()).collect();
  let mut resumed = std::path::Path::new(&a[2]).exists();
  let open = |p: &str| std::fs::OpenOptions::new().create(true).append(true).open(p).unwrap();
  let (mut times, mut forms) = (open(&a[2]), open(&a[3]));
  let mut book = rulebook::new_rulebook();
  book.name_to_id.insert("Rec".into(), app::REC);
  for i in 0..100_000 { book.name_to_id.insert(format!("S{}", i), 2000 + i); }
  let mut prog = Program::new();
  prog.aris.insert(app::REC, 2);
  let heap = new_heap(1 << a[6].parse::<u32>().unwrap(), tids);
  let ids = new_tids(tids);
  let epoch = Instant::now();
  std::thread::spawn(move || loop {
    std::thread::sleep(std::time::Duration::from_millis(100));
    let s = STARTED.load(Relaxed);
    if s != u64::MAX && epoch.elapsed().as_millis() as u64 > s + seconds * 1000 { eprintln!("over {} s", seconds); std::process::exit(3); }
  });
  for line in text.lines() {
    let f: Vec<&str> = line.split('\t').collect();
    if f[4] != "1" || !a[5].contains(f[1]) || done.contains(f[0]) { continue; }
    if resumed { resumed = false; writeln!(times, "{}\tDIED", f[0]).unwrap(); continue; }
    let mut row = String::new();
    for round in 0..(if f[1] == "T" { 1 } else { 5 }) {
      STARTED.store(epoch.elapsed().as_millis() as u64, Relaxed);
      let t0 = Instant::now();
      let term = syntax::read_term(f[3]).unwrap();
      let t1 = Instant::now();
      let rule = syntax::Rule { lhs: Box::new(syntax::Term::Ctr { name: "Main".into(), args: vec![] }), rhs: term };
      let rule = rulebook::sanitize_rule(&rule).unwrap();
      let core = term_to_core(&book, &rule.rhs, &[]);
      let body = build_body(&core, 0);
      let t2 = Instant::now();
      let batch: u64 = if f[1] == "B" && tids == 1 { 20 } else { 1 };
      let build = || { for h in 0..batch { link(&heap, h, alloc_body(&heap, &prog, 0, 0, &[], &body)); } };
      let hosts = || assert!(alloc(&heap, 0, batch) == 0);
      hosts();
      let t3a = Instant::now();
      build();
      let t3 = Instant::now();
      if tids == 1 { for h in 0..batch { normalize_here(&heap, &prog, h) } } else { runtime::normalize(&heap, &prog, &ids, 0, false); }
      let t4 = Instant::now();
      let mut ok = Ok(());
      let mut out = String::new();
      for h in 0..batch {
        let mut r = Reader { prog: None, heap: &heap, levels: HashMap::new(), sides: HashMap::new(), depth: 0, out: String::new() };
        ok = r.read(load_ptr(&heap, h));
        out = r.out;
      }
      let t5 = Instant::now();
      if round == 0 {
        write!(row, "{}\t{}\t{}", f[0], get_cost(&heap) / batch, heap.lvar.iter().map(|l| l.next.load(Relaxed) - l.amin.load(Relaxed)).sum::<u64>() / batch).unwrap();
        match ok { Ok(()) => writeln!(forms, "{}\t{}", f[0], out).unwrap(), Err(e) => writeln!(forms, "{}\tFAIL {}", f[0], e).unwrap() }
      }
      clear(&heap);
      hosts();
      build();
      let h0 = Instant::now();
      if tids == 1 { for h in 0..batch { reduce_here(&heap, &prog, h, false) } } else { reduce(&heap, &prog, &ids, 0, false, false); }
      let h1 = Instant::now();
      let mut l1 = Instant::now();
      let l0 = l1;
      if tids == 1 {
        let mut same = true;
        for h in 0..batch {
          let mut r = Reader { prog: Some(&prog), heap: &heap, levels: HashMap::new(), sides: HashMap::new(), depth: 0, out: String::new() };
          same &= r.read(load_ptr(&heap, h)).is_ok() && r.out == out;
        }
        l1 = Instant::now();
        if !same && round == 0 { eprintln!("{}: lazy reading differs", f[0]); }
      }
      clear(&heap);
      for (x, y, n) in [(t0, t1, 1), (t1, t2, 1), (t3a, t3, batch), (t3, t4, batch), (t4, t5, batch), (h0, h1, batch), (l0, l1, batch)] { write!(row, "\t{}", (y - x).as_nanos() as f64 / n as f64).unwrap(); }
    }
    STARTED.store(u64::MAX, Relaxed);
    writeln!(times, "{}", row).unwrap();
  }
}
fn main() { std::thread::Builder::new().stack_size(4 << 30).spawn(run).unwrap().join().unwrap(); }
