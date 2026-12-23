# Dependent type checker, first order: terms and values are data, variables are
# de Bruijn, a closure is (env, body). No HVM function is ever duplicated.
# fu = depth limit on beta, recursor and conversion steps: running out gives VErr, which fails.
type Tm
  = (Var i) | (App f a) | (Lam b) | (Pi a b) | (Succ n) | Zero | Nat | Typ
  | (Rec p z s n) | (Eq t a b) | Refl | (Ann t ty)
type V
  = (VVar l) | (VApp f a) | (VLam e b) | (VPi a e b) | (VSucc n) | VZero | VNat | VTyp
  | (VRec p z s n) | (VEq t a b) | VRefl | VErr
type L = (C h t) | N
type R = (Ok v) | No

(Nth i L/N) = V/VErr
(Nth i (L/C h t)) = (Nth2 i h t)
(Nth2 0 h t) = h
(Nth2 i h t) = (Nth (- i 1) t)

# Evaluation
(Eval (Tm/Var i) e fu) = (Nth i e)
(Eval (Tm/App f a) e fu) = (VApply (Eval f e fu) (Eval a e fu) fu)
(Eval (Tm/Lam b) e fu) = (V/VLam e b)
(Eval (Tm/Pi a b) e fu) = (V/VPi (Eval a e fu) e b)
(Eval (Tm/Succ n) e fu) = (V/VSucc (Eval n e fu))
(Eval Tm/Zero e fu) = V/VZero
(Eval Tm/Nat e fu) = V/VNat
(Eval Tm/Typ e fu) = V/VTyp
(Eval (Tm/Rec p z s n) e fu) = (VRecur (Eval n e fu) (Eval p e fu) (Eval z e fu) (Eval s e fu) fu)
(Eval (Tm/Eq t a b) e fu) = (V/VEq (Eval t e fu) (Eval a e fu) (Eval b e fu))
(Eval Tm/Refl e fu) = V/VRefl
(Eval (Tm/Ann t ty) e fu) = (Eval t e fu)

(VApply (V/VLam e b) a fu) = (Beta fu e b a)
(VApply (V/VVar l) a fu) = (V/VApp (V/VVar l) a)
(VApply (V/VApp f x) a fu) = (V/VApp (V/VApp f x) a)
(VApply (V/VRec p z s n) a fu) = (V/VApp (V/VRec p z s n) a)
(VApply other a fu) = V/VErr
(Beta 0 e b a) = V/VErr
(Beta fu e b a) = (Eval b (L/C a e) (- fu 1))

(VRecur V/VZero p z s fu) = z
(VRecur (V/VSucc m) p z s fu) = (RecStep fu m p z s)
(VRecur (V/VVar l) p z s fu) = (V/VRec p z s (V/VVar l))
(VRecur (V/VApp f x) p z s fu) = (V/VRec p z s (V/VApp f x))
(VRecur (V/VRec a b c d) p z s fu) = (V/VRec p z s (V/VRec a b c d))
(VRecur other p z s fu) = V/VErr
(RecStep 0 m p z s) = V/VErr
(RecStep fu m p z s) =
  let g = (- fu 1)
  (VApply (VApply s m g) (VRecur m p z s g) g)

# Conversion, with eta. k = number of bound variables so far
(Conv 0 k a b) = 0
(Conv fu k a b) = (ConvA a b k (- fu 1))
(ConvA (V/VVar l) b k fu) = (CVar b l k fu)
(ConvA (V/VApp f a) b k fu) = (CApp b f a k fu)
(ConvA (V/VLam e t) b k fu) = (CLam b e t k fu)
(ConvA (V/VPi a e t) b k fu) = (CPi b a e t k fu)
(ConvA (V/VSucc n) b k fu) = (CSucc b n k fu)
(ConvA V/VZero b k fu) = (CZero b)
(ConvA V/VNat b k fu) = (CNat b)
(ConvA V/VTyp b k fu) = (CTyp b)
(ConvA (V/VRec p z s n) b k fu) = (CRec b p z s n k fu)
(ConvA (V/VEq t x y) b k fu) = (CEq b t x y k fu)
(ConvA V/VRefl b k fu) = (CRefl b)
(ConvA V/VErr b k fu) = 0

(CVar (V/VVar m) l k fu) = (== l m)
(CVar (V/VLam e t) l k fu) = (EtaL (V/VVar l) e t k fu)
(CVar other l k fu) = 0
(CApp (V/VApp g b) f a k fu) = (& (Conv fu k f g) (Conv fu k a b))
(CApp (V/VLam e t) f a k fu) = (EtaL (V/VApp f a) e t k fu)
(CApp other f a k fu) = 0
(CLam (V/VLam d u) e t k fu) =
  (Conv fu (+ k 1) (Beta fu e t (V/VVar k)) (Beta fu d u (V/VVar k)))
(CLam (V/VVar l) e t k fu) = (EtaL (V/VVar l) e t k fu)
(CLam (V/VApp f a) e t k fu) = (EtaL (V/VApp f a) e t k fu)
(CLam (V/VRec p z s n) e t k fu) = (EtaL (V/VRec p z s n) e t k fu)
(CLam other e t k fu) = 0
(CPi (V/VPi b d u) a e t k fu) =
  (& (Conv fu k a b) (Conv fu (+ k 1) (Beta fu e t (V/VVar k)) (Beta fu d u (V/VVar k))))
(CPi other a e t k fu) = 0
(CSucc (V/VSucc m) n k fu) = (Conv fu k n m)
(CSucc other n k fu) = 0
(CZero V/VZero) = 1
(CZero other) = 0
(CNat V/VNat) = 1
(CNat other) = 0
(CTyp V/VTyp) = 1
(CTyp other) = 0
(CRefl V/VRefl) = 1
(CRefl other) = 0
(CRec (V/VRec q y r m) p z s n k fu) =
  (& (& (Conv fu k p q) (Conv fu k z y)) (& (Conv fu k s r) (Conv fu k n m)))
(CRec (V/VLam e t) p z s n k fu) = (EtaL (V/VRec p z s n) e t k fu)
(CRec other p z s n k fu) = 0
(CEq (V/VEq u v w) t x y k fu) = (& (Conv fu k t u) (& (Conv fu k x v) (Conv fu k y w)))
(CEq other t x y k fu) = 0
(EtaL n e t k fu) = (Conv fu (+ k 1) (V/VApp n (V/VVar k)) (Beta fu e t (V/VVar k)))

# Checking: c = types of the variables, e = their values, both by index.
# What a failed premise guards is never started: it sits in a function that matches on the verdict.
(Check (Tm/Lam b) ty k c e fu) = (ChkLam ty b k c e fu)
(Check Tm/Refl ty k c e fu) = (ChkRefl ty k fu)
(Check (Tm/Var i) ty k c e fu) = (ChkConv (Infer (Tm/Var i) k c e fu) ty k fu)
(Check (Tm/App f a) ty k c e fu) = (ChkConv (Infer (Tm/App f a) k c e fu) ty k fu)
(Check (Tm/Pi a b) ty k c e fu) = (ChkConv (Infer (Tm/Pi a b) k c e fu) ty k fu)
(Check (Tm/Succ n) ty k c e fu) = (ChkConv (Infer (Tm/Succ n) k c e fu) ty k fu)
(Check Tm/Zero ty k c e fu) = (Conv fu k V/VNat ty)
(Check Tm/Nat ty k c e fu) = (Conv fu k V/VTyp ty)
(Check Tm/Typ ty k c e fu) = (Conv fu k V/VTyp ty)
(Check (Tm/Rec p z s n) ty k c e fu) = (ChkConv (Infer (Tm/Rec p z s n) k c e fu) ty k fu)
(Check (Tm/Eq t a b) ty k c e fu) = (ChkConv (Infer (Tm/Eq t a b) k c e fu) ty k fu)
(Check (Tm/Ann t u) ty k c e fu) = (ChkConv (Infer (Tm/Ann t u) k c e fu) ty k fu)
(ChkConv (R/Ok v) ty k fu) = (Conv fu k v ty)
(ChkConv R/No ty k fu) = 0
(ChkLam (V/VPi a d t) b k c e fu) =
  (Check b (Beta fu d t (V/VVar k)) (+ k 1) (L/C a c) (L/C (V/VVar k) e) fu)
(ChkLam other b k c e fu) = 0
(ChkRefl (V/VEq t a b) k fu) = (Conv fu k a b)
(ChkRefl other k fu) = 0

(Infer (Tm/Var i) k c e fu) = (OkV (Nth i c))
(Infer (Tm/App f a) k c e fu) = (InfApp (Infer f k c e fu) a k c e fu)
(Infer (Tm/Lam b) k c e fu) = R/No
(Infer (Tm/Pi a b) k c e fu) = (InfPi (Check a V/VTyp k c e fu) a b k c e fu)
(Infer (Tm/Succ n) k c e fu) = (When (Check n V/VNat k c e fu) V/VNat)
(Infer Tm/Zero k c e fu) = (R/Ok V/VNat)
(Infer Tm/Nat k c e fu) = (R/Ok V/VTyp)
(Infer Tm/Typ k c e fu) = (R/Ok V/VTyp)
(Infer (Tm/Rec p z s n) k c e fu) = (InfRec (Check p MotiveTy k c e fu) p z s n k c e fu)
(Infer (Tm/Eq t a b) k c e fu) = (InfEq (Check t V/VTyp k c e fu) t a b k c e fu)
(Infer Tm/Refl k c e fu) = R/No
(Infer (Tm/Ann t u) k c e fu) = (InfAnn (Check u V/VTyp k c e fu) t u k c e fu)
(OkV v) = (R/Ok v)
(When 0 v) = R/No
(When x v) = (R/Ok v)
(InfApp R/No a k c e fu) = R/No
(InfApp (R/Ok v) a k c e fu) = (InfApp2 v a k c e fu)
(InfApp2 (V/VPi t d b) a k c e fu) = (InfApp3 (Check a t k c e fu) a d b e fu)
(InfApp2 other a k c e fu) = R/No
(InfApp3 0 a d b e fu) = R/No
(InfApp3 x a d b e fu) = (R/Ok (Beta fu d b (Eval a e fu)))
(InfPi 0 a b k c e fu) = R/No
(InfPi x a b k c e fu) =
  (When (Check b V/VTyp (+ k 1) (L/C (Eval a e fu) c) (L/C (V/VVar k) e) fu) V/VTyp)
(InfEq 0 t a b k c e fu) = R/No
(InfEq x t a b k c e fu) = (InfEq2 (Eval t e fu) a b k c e fu)
(InfEq2 v a b k c e fu) = (When (& (Check a v k c e fu) (Check b v k c e fu)) V/VTyp)
(InfAnn 0 t u k c e fu) = R/No
(InfAnn x t u k c e fu) = (InfAnn2 (Eval u e fu) t k c e fu)
(InfAnn2 v t k c e fu) = (When (Check t v k c e fu) v)
# motive : Nat -> Type; step : (n : Nat) -> P n -> P (Succ n), with P in the environment
MotiveTy = (V/VPi V/VNat L/N Tm/Typ)
StepTy = (Tm/Pi (Tm/App (Tm/Var 1) (Tm/Var 0)) (Tm/App (Tm/Var 2) (Tm/Succ (Tm/Var 1))))
(InfRec 0 p z s n k c e fu) = R/No
(InfRec x p z s n k c e fu) = (InfRec2 (Eval p e fu) z s n k c e fu)
(InfRec2 p z s n k c e fu) =
  (InfRec3 (& (Check n V/VNat k c e fu)
           (& (Check z (VApply p V/VZero fu) k c e fu)
              (Check s (V/VPi V/VNat (L/C p L/N) StepTy) k c e fu))) p n e fu)
(InfRec3 0 p n e fu) = R/No
(InfRec3 x p n e fu) = (R/Ok (VApply p (Eval n e fu) fu))

# Test definitions. Kind = i % 12, size q = 2 + (i / 12) % 4
(Num 0) = Tm/Zero
(Num n) = (Tm/Succ (Num (- n 1)))
(Add a b) = (Tm/Rec (Tm/Lam Tm/Nat) b (Tm/Lam (Tm/Lam (Tm/Succ (Tm/Var 0)))) a)
(EqN a b) = (Tm/Eq Tm/Nat a b)
IdTy = (Tm/Pi Tm/Typ (Tm/Pi (Tm/Var 0) (Tm/Var 1)))
NN = (Tm/Pi Tm/Nat Tm/Nat)
Two = (Tm/Ann
  (Tm/Lam (Tm/Lam (Tm/Lam (Tm/App (Tm/Var 1) (Tm/App (Tm/Var 1) (Tm/Var 0))))))
  (Tm/Pi Tm/Typ (Tm/Pi (Tm/Pi (Tm/Var 0) (Tm/Var 1)) (Tm/Pi (Tm/Var 1) (Tm/Var 2)))))
# two (Nat -> Nat) (two Nat) succ q = q + 4
(TwoTwo q) = (Tm/App (Tm/App (Tm/App (Tm/App Two NN) (Tm/App Two Tm/Nat)) (Tm/Lam (Tm/Succ (Tm/Var 0)))) (Num q))
(Wrap 0 x) = x
(Wrap n x) = (Tm/Succ (Wrap (- n 1) x))
(Def 0 q) = (Tm/Ann (Tm/Lam (Tm/Lam (Tm/Var 0))) IdTy)
(Def 1 q) = (Tm/Ann (Tm/Lam (Tm/Lam (Tm/Var 1))) IdTy)
(Def 2 q) = (Tm/Ann Tm/Refl (EqN (Add (Num q) (Num 2)) (Num (+ q 2))))
(Def 3 q) = (Tm/Ann Tm/Refl (EqN (Add (Num q) (Num 2)) (Num (+ q 3))))
(Def 4 q) = (Tm/Ann Tm/Refl (EqN (TwoTwo q) (Num (+ q 4))))
(Def 5 q) = (Tm/Ann Tm/Refl (EqN (TwoTwo q) (Num (+ q 5))))
(Def 6 q) = (Tm/Ann (Tm/Lam (Tm/App (Tm/App (Tm/Var 0) IdTy) (Tm/Var 0))) (Tm/Pi IdTy IdTy))
(Def 7 q) = (Tm/Ann (Tm/Lam (Tm/App (Tm/Var 0) (Tm/Var 0))) NN)
(Def 8 q) = (Tm/Ann (Tm/Lam Tm/Refl) (Tm/Pi NN (Tm/Eq NN (Tm/Var 0) (Tm/Lam (Tm/App (Tm/Var 1) (Tm/Var 0))))))
(Def 9 q) = (Tm/Ann (Tm/Lam Tm/Refl) (Tm/Pi Tm/Nat (EqN (Add (Tm/Var 0) Tm/Zero) (Tm/Var 0))))
(Def 10 q) = (Tm/Ann (Tm/Lam Tm/Refl) (Tm/Pi Tm/Nat (EqN (Add (Num q) (Tm/Var 0)) (Wrap q (Tm/Var 0)))))
(Def x q) = (Tm/Ann (Num q) (Tm/Rec (Tm/Lam Tm/Typ) Tm/Nat (Tm/Lam (Tm/Lam Tm/Typ)) Tm/Zero))

(IsOk R/No) = 0
(IsOk (R/Ok v)) = 1
(Verdict i) = (IsOk (Infer (Def (% i 12) (+ 2 (% (/ i 12) 4))) 0 L/N L/N 100))

# Balanced split of [lo, lo + n)
(Run lo n) = (RunGo (< n 2) lo n)
(RunGo 0 lo n) =
  let h = (/ n 2)
  (+ (Run lo h) (Run (+ lo h) (- n h)))
(RunGo x lo n) = (Verdict lo)
# Bit i = verdict of definition i
(Mask 0) = 0
(Mask n) = let i = (- n 1) (+ (<< (Verdict i) i) (Mask i))
