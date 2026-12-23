// Throwaway: cost of one GPU trip vs one CPU core on tiny irregular work (weak-head steps).
// Build: swiftc -O bench.swift -o bench      Run: ./bench | ./bench startup <salt> | ./bench noop
import Foundation
import Metal
import QuartzCore

let VAR: UInt32 = 0, LAM: UInt32 = 1, APP: UInt32 = 2, CON: UInt32 = 3
struct Node { var tag: UInt32; var a: UInt32; var b: UInt32 }
struct Clo { var term: UInt32; var env: Int32 }
struct Env { var term: UInt32; var env: Int32; var next: Int32 }

func shader(_ salt: UInt32) -> String {
  """
  #include <metal_stdlib>
  using namespace metal;
  struct Node { uint tag; uint a; uint b; };
  struct Clo { uint term; int env; };
  struct Env { uint term; int env; int next; };
  kernel void empty_k(device uint* out [[buffer(2)]], uint gid [[thread_position_in_grid]]) {
    if (gid == \(salt)u) out[0] = 1;
  }
  kernel void whnf(device const Node* nodes [[buffer(0)]], device const uint* roots [[buffer(1)]],
                   device uint* out [[buffer(2)]], uint gid [[thread_position_in_grid]]) {
    if (gid == \(salt)u) return;
    uint t = roots[gid]; int env = -1; int ne = 0; int sp = 0; uint beta = 0;
    Env envs[3]; Clo stk[16];
    while (true) {
      Node n = nodes[t];
      if (n.tag == 2u) { if (sp == 16) break; stk[sp].term = n.b; stk[sp].env = env; sp++; t = n.a; }
      else if (n.tag == 1u) {
        if (sp == 0 || beta == 3u) break;
        Clo c = stk[--sp];
        envs[ne].term = c.term; envs[ne].env = c.env; envs[ne].next = env; env = ne++; t = n.a; beta++;
      }
      else if (n.tag == 0u) { int e = env; for (uint i = n.a; i > 0; i--) e = envs[e].next; t = envs[e].term; env = envs[e].env; }
      else break;
    }
    out[gid] = (t << 8) | (beta << 5) | uint(sp);
  }
  """
}

// Same algorithm, one core. Scratch space is allocated once by the caller.
@inline(never)
func cpuRun(_ n: Int, _ nodes: UnsafePointer<Node>, _ roots: UnsafePointer<UInt32>,
            _ out: UnsafeMutablePointer<UInt32>, _ envs: UnsafeMutablePointer<Env>, _ stk: UnsafeMutablePointer<Clo>) {
  for gid in 0..<n {
    var t = roots[gid]; var env: Int32 = -1; var ne: Int32 = 0; var sp = 0; var beta: UInt32 = 0
    loop: while true {
      let nd = nodes[Int(t)]
      switch nd.tag {
      case 2:
        if sp == 16 { break loop }
        stk[sp] = Clo(term: nd.b, env: env); sp += 1; t = nd.a
      case 1:
        if sp == 0 || beta == 3 { break loop }
        sp -= 1; let c = stk[sp]
        envs[Int(ne)] = Env(term: c.term, env: c.env, next: env); env = ne; ne += 1; t = nd.a; beta += 1
      case 0:
        var e = env; var i = nd.a
        while i > 0 { e = envs[Int(e)].next; i -= 1 }
        t = envs[Int(e)].term; env = envs[Int(e)].env
      default: break loop
      }
    }
    out[gid] = (t << 8) | (beta << 5) | UInt32(sp)
  }
}

@inline(__always) func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
func us(_ t0: UInt64) -> Double { Double(now() - t0) / 1000 }
func med(_ a: [Double]) -> Double { a.sorted()[a.count / 2] }
func pct(_ a: [Double], _ p: Double) -> Double { let s = a.sorted(); return s[min(s.count - 1, Int(Double(s.count) * p))] }
func f(_ x: Double) -> String { x >= 100 ? String(format: "%.0f", x) : String(format: "%.2f", x) }

struct RNG { var s: UInt64
  mutating func next(_ n: Int) -> Int { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Int(s % UInt64(n)) } }

// Random term: a spine of 0..3 arguments applied to 0..3 lambdas over a random body.
func gen(_ nodes: inout [Node], _ r: inout RNG, _ depth: Int, _ budget: Int) -> UInt32 {
  let at = nodes.count; nodes.append(Node(tag: CON, a: UInt32(r.next(8)), b: 0))
  let k = budget <= 1 ? 0 : r.next(10)
  if k < 3 { if depth > 0 && r.next(4) != 0 { nodes[at] = Node(tag: VAR, a: UInt32(r.next(depth)), b: 0) } }
  else if k < 5 { let body = gen(&nodes, &r, depth + 1, budget - 1); nodes[at] = Node(tag: LAM, a: body, b: 0) }
  else { let x = gen(&nodes, &r, depth, budget / 2); let y = gen(&nodes, &r, depth, budget / 2); nodes[at] = Node(tag: APP, a: x, b: y) }
  return UInt32(at)
}
func item(_ nodes: inout [Node], _ r: inout RNG) -> UInt32 {
  let args = r.next(4), lams = r.next(4)
  var spine: [Int] = []
  for _ in 0..<args { spine.append(nodes.count); nodes.append(Node(tag: APP, a: 0, b: 0)) }
  var lamAt: [Int] = []
  for _ in 0..<lams { lamAt.append(nodes.count); nodes.append(Node(tag: LAM, a: 0, b: 0)) }
  var head = gen(&nodes, &r, lams, 6)
  for l in lamAt.reversed() { nodes[l].a = head; head = UInt32(l) }
  for s in spine.reversed() { nodes[s].a = head; nodes[s].b = gen(&nodes, &r, 0, 3); head = UInt32(s) }
  return head
}

let argv = CommandLine.arguments
if argv.count > 1 && argv[1] == "noop" { exit(0) }
pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0)
let salt: UInt32 = argv.count > 2 ? UInt32(argv[2])! : 0xFFFF_FFFF

var t0 = now()
let dev = MTLCreateSystemDefaultDevice()!; let tDev = us(t0)
t0 = now(); let queue = dev.makeCommandQueue()!; let tQueue = us(t0)
t0 = now(); let lib = try dev.makeLibrary(source: shader(salt), options: nil); let tLib = us(t0)
t0 = now()
let fnE = lib.makeFunction(name: "empty_k")!, fnW = lib.makeFunction(name: "whnf")!
let psoE = try dev.makeComputePipelineState(function: fnE)
let psoW = try dev.makeComputePipelineState(function: fnW)
let tPso = us(t0)

func trip(_ pso: MTLComputePipelineState, _ bufs: [MTLBuffer?], _ n: Int) -> (wall: Double, gpu: Double) {
  autoreleasepool {
    let t = now()
    let cb = queue.makeCommandBuffer()!
    let enc = cb.makeComputeCommandEncoder()!
    enc.setComputePipelineState(pso)
    for (i, b) in bufs.enumerated() { if let b = b { enc.setBuffer(b, offset: 0, index: i) } }
    enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: min(n, pso.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
    enc.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    let w = us(t)
    if cb.status != .completed { print("GPU ERROR: \(String(describing: cb.error))"); exit(1) }
    return (w, (cb.gpuEndTime - cb.gpuStartTime) * 1e6)
  }
}
let small = dev.makeBuffer(length: 16, options: .storageModeShared)!

if argv.count > 1 && argv[1] == "startup" {
  t0 = now(); _ = trip(psoE, [nil, nil, small], 1); let tFirst = us(t0)
  print(String(format: "device %.3f queue %.3f library %.3f pipelines %.3f firstDispatch %.3f total %.3f (ms)",
               tDev / 1000, tQueue / 1000, tLib / 1000, tPso / 1000, tFirst / 1000, (tDev + tQueue + tLib + tPso + tFirst) / 1000))
  exit(0)
}

print("device \(dev.name), threadExecutionWidth \(psoW.threadExecutionWidth), maxThreadsPerGroup \(psoW.maxTotalThreadsPerThreadgroup)")

// Where one trip goes: ./bench breakdown
if argv.count > 1 && argv[1] == "breakdown" {
  for n in [1, 1000, 20000, 146000] {
    var r = RNG(s: 42); var src: [Node] = [], roots: [UInt32] = []
    for _ in 0..<n { roots.append(item(&src, &r)) }
    let nb = dev.makeBuffer(bytes: src, length: src.count * 12, options: .storageModeShared)!
    let rb = dev.makeBuffer(bytes: roots, length: n * 4, options: .storageModeShared)!
    let ob = dev.makeBuffer(length: n * 4, options: .storageModeShared)!
    var a: [Double] = [], b: [Double] = [], c: [Double] = [], d: [Double] = []
    for _ in 0..<300 {
      autoreleasepool {
        let t = CACurrentMediaTime()
        let cb = queue.makeCommandBuffer()!; let enc = cb.makeComputeCommandEncoder()!
        let pso = n == 1 ? psoE : psoW
        enc.setComputePipelineState(pso)
        enc.setBuffer(nb, offset: 0, index: 0); enc.setBuffer(rb, offset: 0, index: 1); enc.setBuffer(ob, offset: 0, index: 2)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: min(n, pso.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        let t1 = CACurrentMediaTime()
        a.append((cb.gpuStartTime - t) * 1e6); b.append((cb.gpuEndTime - cb.gpuStartTime) * 1e6)
        c.append((t1 - cb.gpuEndTime) * 1e6); d.append((t1 - t) * 1e6)
      }
    }
    print("BREAKDOWN \(n == 1 ? "empty" : "N=\(n)") median us: submit->gpuStart \(f(med(a))) gpu \(f(med(b))) gpuEnd->return \(f(med(c))) total \(f(med(d))) (total min \(f(d.min()!)) p95 \(f(pct(d, 0.95))))")
  }
  exit(0)
}

// 2. Empty dispatch: 5 rounds of 1000, back to back, and with idle gaps before each.
for _ in 0..<20 { _ = trip(psoE, [nil, nil, small], 1) }
var meds: [Double] = [], p95s: [Double] = [], gpus: [Double] = []
for _ in 0..<5 {
  var w: [Double] = [], g: [Double] = []
  for _ in 0..<1000 { let r = trip(psoE, [nil, nil, small], 1); w.append(r.wall); g.append(r.gpu) }
  meds.append(med(w)); p95s.append(pct(w, 0.95)); gpus.append(med(g))
}
print("EMPTY back-to-back us: median min \(f(meds.min()!)) med \(f(med(meds))) | p95 min \(f(p95s.min()!)) med \(f(med(p95s))) | gpu-side median \(f(med(gpus)))")
var spin: [Double] = []
for _ in 0..<5 {
  var w: [Double] = []
  for _ in 0..<1000 {
    autoreleasepool {
      let t = now()
      let cb = queue.makeCommandBuffer()!
      let enc = cb.makeComputeCommandEncoder()!
      enc.setComputePipelineState(psoE); enc.setBuffer(small, offset: 0, index: 2)
      enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
      enc.endEncoding(); cb.commit()
      while cb.status.rawValue < MTLCommandBufferStatus.completed.rawValue {}
      w.append(us(t))
    }
  }
  spin.append(med(w))
}
print("EMPTY back-to-back, spinning on status instead of waitUntilCompleted, us: median min \(f(spin.min()!)) med \(f(med(spin)))")
for gap in [1.0, 10.0, 50.0] {
  var meds: [Double] = [], p95s: [Double] = []
  for _ in 0..<5 {
    var w: [Double] = []
    for _ in 0..<40 { usleep(useconds_t(gap * 1000)); w.append(trip(psoE, [nil, nil, small], 1).wall) }
    meds.append(med(w)); p95s.append(pct(w, 0.95))
  }
  print("EMPTY after \(Int(gap)) ms idle us: median min \(f(meds.min()!)) med \(f(med(meds))) | p95 min \(f(p95s.min()!)) med \(f(med(p95s)))")
}

// 3. Toy work.
let envs = UnsafeMutablePointer<Env>.allocate(capacity: 3)
let stk = UnsafeMutablePointer<Clo>.allocate(capacity: 16)
for n in [100, 1000, 2000, 3000, 5000, 7000, 10000, 20000, 50000, 146000, 1_000_000] {
  var r = RNG(s: 0x9E3779B97F4A7C15 &+ UInt64(n))
  var src: [Node] = [], roots: [UInt32] = []
  for _ in 0..<n { roots.append(item(&src, &r)) }
  t0 = now()
  let nb = dev.makeBuffer(length: src.count * MemoryLayout<Node>.stride, options: .storageModeShared)!
  let rb = dev.makeBuffer(length: n * 4, options: .storageModeShared)!
  let ob = dev.makeBuffer(length: n * 4, options: .storageModeShared)!
  let tAlloc = us(t0)
  let np = nb.contents().bindMemory(to: Node.self, capacity: src.count)
  let rp = rb.contents().bindMemory(to: UInt32.self, capacity: n)
  let op = ob.contents().bindMemory(to: UInt32.self, capacity: n)
  var fills: [Double] = []
  for _ in 0..<7 {
    let t = now()
    // node-by-node write with a tag test, as serialising terms into the buffer would do
    src.withUnsafeBufferPointer { s in
      var w = 0
      for nd in s { np[w] = nd; w += 1 }
    }
    roots.withUnsafeBufferPointer { s in for i in 0..<n { rp[i] = s[i] } }
    fills.append(us(t))
  }
  var cpuOut = [UInt32](repeating: 0, count: n)
  let reps = n >= 146000 ? 15 : 51
  var c: [Double] = [], w: [Double] = [], g: [Double] = [], idle: [Double] = [], mism = 0
  cpuOut.withUnsafeMutableBufferPointer { co in
    cpuRun(n, np, rp, co.baseAddress!, envs, stk)
    _ = trip(psoW, [nb, rb, ob], n)
    for _ in 0..<reps {
      let t = now(); cpuRun(n, np, rp, co.baseAddress!, envs, stk); c.append(us(t))
      memset(ob.contents(), 0, n * 4)
      let res = trip(psoW, [nb, rb, ob], n); w.append(res.wall); g.append(res.gpu)
      for i in 0..<n where op[i] != co[i] { mism += 1 }
    }
    for _ in 0..<11 { usleep(20_000); idle.append(trip(psoW, [nb, rb, ob], n).wall) }
  }
  var beta = [0, 0, 0, 0], maxSp = 0
  for v in cpuOut { beta[Int((v >> 5) & 7)] += 1; maxSp = max(maxSp, Int(v & 31)) }
  print("N=\(n) nodes/item \(f(Double(src.count) / Double(n))) betas0-3 \(beta.map { $0 * 100 / n })% maxStackLeft \(maxSp) | us min/med: cpu \(f(c.min()!))/\(f(med(c))) gpu \(f(w.min()!))/\(f(med(w))) gpuExec \(f(g.min()!))/\(f(med(g))) gpuAfter20msIdle \(f(idle.min()!))/\(f(med(idle))) fill \(f(fills.min()!))/\(f(med(fills))) alloc \(f(tAlloc)) | mismatches \(mism) reps \(reps)")
}

// 4. Fresh items each rep, so the CPU branch predictor cannot memorise them. Data pre-touched (in cache where it fits).
do {
  let total = 1_000_000
  var r = RNG(s: 0x1234_5678_9ABC_DEF1)
  var src: [Node] = [], roots: [UInt32] = [], starts: [Int] = []
  for _ in 0..<total { starts.append(src.count); roots.append(item(&src, &r)) }
  starts.append(src.count)
  let nb = dev.makeBuffer(bytes: src, length: src.count * 12, options: .storageModeShared)!
  let rb = dev.makeBuffer(bytes: roots, length: total * 4, options: .storageModeShared)!
  let ob = dev.makeBuffer(length: total * 4, options: .storageModeShared)!
  let np = nb.contents().bindMemory(to: Node.self, capacity: src.count)
  let rp = rb.contents().bindMemory(to: UInt32.self, capacity: total)
  let op = ob.contents().bindMemory(to: UInt32.self, capacity: total)
  var co = [UInt32](repeating: 0, count: total)
  var at = 0, sink: UInt32 = 0
  for n in [100, 1000, 3000, 5000, 7000, 10000, 15000, 20000, 30000, 50000, 146000] {
    var c: [Double] = [], w: [Double] = [], mism = 0
    let reps = n >= 146000 ? 6 : (n >= 30000 ? 19 : 45)
    for _ in 0..<reps {
      if at + n > total { at = 0 }
      for i in starts[at]..<starts[at + n] { sink &+= np[i].tag }
      co.withUnsafeMutableBufferPointer { b in
        let t = now(); cpuRun(n, np, rp + at, b.baseAddress!, envs, stk); c.append(us(t))
      }
      memset(ob.contents(), 0, n * 4)
      autoreleasepool {
        let t = now()
        let cb = queue.makeCommandBuffer()!
        let enc = cb.makeComputeCommandEncoder()!
        enc.setComputePipelineState(psoW)
        enc.setBuffer(nb, offset: 0, index: 0); enc.setBuffer(rb, offset: at * 4, index: 1); enc.setBuffer(ob, offset: 0, index: 2)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: min(n, psoW.maxTotalThreadsPerThreadgroup), height: 1, depth: 1))
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        w.append(us(t))
        if cb.status != .completed { print("GPU ERROR"); exit(1) }
      }
      for i in 0..<n where op[i] != co[i] { mism += 1 }
      at += n
    }
    print("FRESH N=\(n) us min/med: cpu \(f(c.min()!))/\(f(med(c))) gpu \(f(w.min()!))/\(f(med(w))) | cpu ns/item med \(f(med(c) * 1000 / Double(n))) mismatches \(mism) reps \(reps)")
  }
  if sink == 1 { print("") }
}
