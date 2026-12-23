// h GOALS MODE LOGIC MUL RLIMIT OUT : one line per goal: verdict ns
#include <z3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach_time.h>
static Z3_context c; static Z3_sort I;
static void onerr(Z3_context c, Z3_error_code e){ fprintf(stderr,"z3 error %s\n",Z3_get_error_msg(c,e)); exit(1);}
static double now(){ static mach_timebase_info_data_t t; if(!t.denom) mach_timebase_info(&t); return (double)mach_absolute_time()*t.numer/t.denom; }
static char *p; static int nl;
static char *tok(){ while(*p==' ')p++; char*s=p; while(*p&&*p!=' '&&*p!='\n')p++; if(*p){*p=0;p++;} return s; }
static Z3_ast *atom; static int cap;
static Z3_ast num(const char*s){ return Z3_mk_numeral(c,s,I); }
static Z3_ast lin(Z3_ast first){ int n=atoi(tok()); Z3_ast a[n+1]; int k=0; if(first) a[k++]=first;
  for(int i=0;i<n;i++){ int id=atoi(tok()); char*co=tok(); Z3_ast x=atom[id]; if(strcmp(co,"1")){ Z3_ast m[2]={num(co),x}; x=Z3_mk_mul(c,2,m);} a[k++]=x; }
  return k==0?num("0"):k==1?a[0]:Z3_mk_add(c,k,a); }
static Z3_ast form(){ char*t=tok(); if(*t=='L'){ Z3_ast b=num(tok()); return Z3_mk_le(c,lin(0),b);} int n=atoi(tok()); if(!n) return *t=='&'?Z3_mk_true(c):Z3_mk_false(c);
  Z3_ast *a=malloc(n*sizeof*a); for(int i=0;i<n;i++)a[i]=form(); Z3_ast r=*t=='&'?Z3_mk_and(c,n,a):Z3_mk_or(c,n,a); free(a); return r; }
int main(int ac,char**av){
  const char*mode=av[2],*logic=av[3]; nl=atoi(av[4]); unsigned rl=atoi(av[5]);
  for(int i=7;i+1<ac;i+=2) Z3_global_param_set(av[i],av[i+1]);
  FILE*f=fopen(av[1],"r"),*o=fopen(av[6],"w"); char*line=0; size_t lc=0;
  Z3_ast*facts=0; int fcap=0,nf=0; int*scope=0; Z3_solver s=0; int fill=0; char v='?'; int total=0; Z3_ast q=0; int*tk=0; double setup=0, build=0;
  cap=1<<20; atom=calloc(cap,sizeof*atom); facts=calloc(1<<16,sizeof*facts); tk=calloc(1<<16,sizeof*tk);
  int asserted=0; double pend=0; Z3_ast T=0,F=0; double t0;
  while(getline(&line,&lc,f)>0){ p=line; char k=*p; p+=1; double b0=now();
    if(k=='N'){ if(s){Z3_solver_dec_ref(c,s);s=0;} if(c) Z3_del_context(c); t0=now(); Z3_config g=Z3_mk_config(); c=Z3_mk_context(g); Z3_del_config(g); Z3_set_error_handler(c,onerr); I=Z3_mk_int_sort(c);
      s=!strcmp(logic,"simple")?Z3_mk_simple_solver(c):!strcmp(logic,"default")?Z3_mk_solver(c):Z3_mk_solver_for_logic(c,Z3_mk_string_symbol(c,logic)); Z3_solver_inc_ref(c,s);
      if(rl){Z3_params pr=Z3_mk_params(c);Z3_params_inc_ref(c,pr);Z3_params_set_uint(c,pr,Z3_mk_string_symbol(c,"rlimit"),rl);Z3_solver_set_params(c,s,pr);Z3_params_dec_ref(c,pr);}
      setup+=now()-t0; asserted=nf=0; T=Z3_mk_true(c); continue; }
    if(k=='A'){ int id=atoi(tok()); char*kind=tok(); char*sig=tok(); int n=atoi(tok()); Z3_ast a[n+1]; Z3_sort so[n+1]; for(int i=0;i<n;i++){ char*k0=tok(); a[i]=lin(strcmp(k0,"0")?num(k0):0); so[i]=I; }
      if(*kind=='m'&&nl&&n==2) atom[id]=Z3_mk_mul(c,2,a);
      else { char nm[64]; snprintf(nm,64,"f%s_%d",sig,n); atom[id]=Z3_mk_app(c,Z3_mk_func_decl(c,Z3_mk_string_symbol(c,nm),n,so,I),n,a);} build+=now()-b0; continue; }
    if(k=='G'){ v=*tok(); fill=atoi(tok()); total=atoi(tok()); build+=now()-b0; continue; }
    if(k=='F'){ facts[fill++]=form(); build+=now()-b0; continue; }
    if(k=='Q'){ q=form(); build+=now()-b0; continue; }
    if(k=='T'){ int n=atoi(tok()); for(int i=0;i<n;i++)tk[i]=atoi(tok());
      static int sh; Z3_lbool r; double a0;
      if(*mode=='i'){ // one solver per function, a scope per fact that says something
        static Z3_ast *in=0; if(!in) in=calloc(1<<16,sizeof*in);
        a0=now(); int i=0; while(i<asserted&&i<total&&in[i]==facts[i]) i++;
        int pops=0; for(int j=i;j<asserted;j++) pops+=in[j]!=T; if(pops) Z3_solver_pop(c,s,pops);
        for(;i<total;i++){ in[i]=facts[i]; if(facts[i]!=T){Z3_solver_push(c,s);Z3_solver_assert(c,s,facts[i]);} } asserted=total;
        Z3_solver_push(c,s); Z3_solver_assert(c,s,q); r=Z3_solver_check(c,s); Z3_solver_pop(c,s,1);
      } else { // r: only the facts zct found related
        a0=now(); Z3_solver_push(c,s); for(int i=0;i<n;i++) Z3_solver_assert(c,s,facts[tk[i]]); Z3_solver_assert(c,s,q); r=Z3_solver_check(c,s); Z3_solver_pop(c,s,1); }
      double d=now()-a0; fprintf(o,"%c %c %.0f\n",v,r==Z3_L_FALSE?'P':r==Z3_L_TRUE?'S':'?',d); }
  }
  fprintf(stderr,"setup %.1f ms, building terms %.1f ms\n",setup/1e6,build/1e6); fclose(o); return 0; }
