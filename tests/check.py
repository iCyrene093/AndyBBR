"""Compile the module's RTT helpers and gain decision in a host fixture."""
from pathlib import Path
import subprocess, tempfile, os
src = Path(__file__).resolve().parents[1].joinpath("tcp_andybbr.c").read_text()
stub = r"""
#include <stdint.h>
#include <stdbool.h>
#include <assert.h>
#include <stdio.h>
typedef uint32_t u32;
typedef uint64_t u64;
#define BW_SCALE 24
#define div_u64(a,b) ((a)/(b))
#define BW_UNIT (1u<<BW_SCALE)
#define bbr_bw(sk) ((sk)->peak)
#define min(a,b) ((a)<(b)?(a):(b))
#define max(a,b) ((a)>(b)?(a):(b))
#define min_not_zero(a,b) ((a)&&(b)?min(a,b):max(a,b))
#define min_t(t,a,b) min((t)(a),(t)(b))
#define clamp_t(t,a,b,c) min(max((t)(a),(t)(b)),(t)(c))
#define bbr_cwnd_gain 512U
#define BBR_UNIT 256U
struct bbr {u32 min_rtt_us, bulk_now, bulk_prev, early_hi, early_rtt,
  lt_use_bw, rtt_cnt, early_samples, severe, pressure, reserve, qualified, delivered_bw, full_bw_reached;};
struct sock {struct bbr state; u32 srtt_us, bdp, peak, delivered, total_retrans, reordering;};
#define tcp_sock sock
#define inet_csk_ca(sk) (&(sk)->state)
#define tcp_sk(sk) (sk)
#define bbr_bdp(sk,bw,gain) ((sk)->bdp*(gain)/256U)
"""
tests = r"""
int main(void) {
  struct sock s = {0};
  struct bbr *b = &s.state;
  s.bdp=256; b->rtt_cnt=10; b->early_samples=3;
  for (u32 t=128;t<655360;t++) {
    u32 enc=andy_encode_rtt(t), dec=andy_decode_rtt(enc);
    assert(enc<=2047 && dec<=t && t-dec<512);
  }
  assert(andy_encode_rtt(655360)>2047);
  for (u32 base=1000;base<=200000;base+=1000) {
    for (u32 d=base;d<640000;d+=5000) {
      u32 e=andy_encode_rtt(d);
      b->min_rtt_us=base; b->early_hi=e>>9; b->early_rtt=e&511;
      b->bulk_now=e; s.srtt_us=d<<3;
      b->reserve=0;
      u32 g=andy_cwnd_gain(&s);
      assert(g>=512 && g<=992);
      if (d<2*base) assert(g==512);
      if (base==24000 && d==64000) assert(g>512);
      b->reserve=15; assert(andy_cwnd_gain(&s)<=g);
      s.srtt_us=(d+30000)<<3; assert(andy_cwnd_gain(&s)<=g);
      b->severe=1; assert(andy_cwnd_gain(&s)==512); b->severe=0;
      b->lt_use_bw=1; assert(andy_cwnd_gain(&s)==512); b->lt_use_bw=0;
      s.bdp=127; assert(andy_cwnd_gain(&s)==512); s.bdp=256;
      b->min_rtt_us=UINT32_MAX; assert(andy_cwnd_gain(&s)==512);
    }
  }
  assert(andy_rate(0,123)==123 && andy_rate(345,0)==345);
  assert(andy_rate(1000,600)==900 && andy_rate(1000,1400)==1200);
  assert(andy_rate(UINT32_MAX,1)<UINT32_MAX);
  for (u32 i=1;i<200000;i+=13) {
    assert(andy_rate(i,2*i)>=i && andy_rate(i,2*i)<=2*i);
    assert(andy_rate(2*i,i)>=i && andy_rate(2*i,i)<=2*i);
  }
  *b=(struct bbr){.min_rtt_us=12000,.early_rtt=250,.early_samples=3,
  .bulk_now=250,.rtt_cnt=25,.full_bw_reached=1,.reserve=15};
  s.bdp=1000;s.peak=1400000;s.srtt_us=32000<<3;
  assert(andy_limit(&s,s.peak,3300,100)==3300);
  u32 prev=0;
  for (u32 rate=1;rate<2*s.peak;rate+=101) {
    b->delivered_bw=rate;
    u32 cap=andy_limit(&s,s.peak,3300,100);
    assert(cap>=2100 && cap<=3300 && cap>=prev);
    b->pressure=2;assert(andy_limit(&s,s.peak,3300,100)<=cap);b->pressure=0;
    prev=cap;
  }
  assert(prev>2100 && prev<3300);
  b->lt_use_bw=1;assert(andy_limit(&s,s.peak,3300,100)==3300);
  b->lt_use_bw=0;b->full_bw_reached=0;
  assert(andy_limit(&s,s.peak,3300,100)==3300);
  b->full_bw_reached=1;b->qualified=0;
  b->pressure=0;b->reserve=0;
  s.bdp=65;assert(andy_cwnd_gain(&s)==512 && !b->qualified);
  s.bdp=128;assert(andy_cwnd_gain(&s)>512 && b->qualified);
  s.bdp=65;assert(andy_cwnd_gain(&s)>512 && b->qualified);
  b->pressure=1;assert(andy_cwnd_gain(&s)==512 && !b->qualified);
  b->pressure=0;s.bdp=130;assert(andy_cwnd_gain(&s)>512);
  s.bdp=31;assert(andy_cwnd_gain(&s)==512 && !b->qualified);
  s.bdp=256;assert(andy_cwnd_gain(&s)>512);
  s.bdp=65;s.srtt_us=60000<<3;
  assert(andy_cwnd_gain(&s)==512 && b->qualified);
  s.srtt_us=32000<<3;assert(andy_cwnd_gain(&s)>512);
  s.srtt_us=35000<<3;
  assert(andy_limit(&s,s.peak,3300,100)<prev);
  b->severe=1;assert(andy_cwnd_gain(&s)==512 && !b->qualified);
  puts("Delivery rate and inflight limit checks passed");
  puts("RTT encoding and window gain checks passed");
}
"""
helpers = src[src.index('static u32 andy_encode_rtt'):src.index('/* Inspired by BBRv3')]
gain = src[src.index('static u32 andy_cwnd_gain'):src.index('static void bbr_update_gains')]
gain+=src[src.index('static u32 andy_rate'):src.index('/* Estimate the bandwidth based')]
with tempfile.TemporaryDirectory() as tmp:
    binary = tmp+'/check'
    subprocess.run([os.environ.get('CC','cc'),'-std=c11','-O2','-x','c','-','-o',binary],input=stub+helpers+gain+tests,text=True,check=True)
    subprocess.run([binary],check=True)
