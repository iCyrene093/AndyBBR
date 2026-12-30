"""Compare the two actual gain functions with identical synthetic inputs.
Run with the path to 1.4.0 tcp_andybbr.c. This is not a kernel simulation.
"""
import sys, tempfile, subprocess
from pathlib import Path
root = Path(__file__).resolve().parents[1]
src=(root/'tcp_andybbr.c').read_text()
ref=Path(sys.argv[1]).read_text()
assert 'MODULE_VERSION("1.4.0")' in ref
stub=(root/'tests/check.py').read_text().split('stub = r"""')[1].split('"""')[0]
stub=stub.replace('u32 min_rtt_us,','u32 mode,cycle_idx,pacing_gain,cwnd_gain,min_rtt_us,')
stub+="""
#define max_t(t,a,b) max((t)(a),(t)(b))
#define WARN_ONCE(a,b,c) assert(0)
enum {BBR_STARTUP,BBR_DRAIN,BBR_PROBE_BW,BBR_PROBE_RTT};
static const u32 bbr_high_gain=739,bbr_drain_gain=88;
static const u32 bbr_pacing_gain[]={320,192,256,256,256,256,256,256};
"""
old=ref[ref.index('static u32 andy_cwnd_gain'):ref.index('static void bbr_update_model')]
old=old.replace('andy_cwnd_gain','old_gain').replace('bbr_update_gains','old_gains')
new=src[src.index('static u32 andy_encode_rtt'):src.index('/* Inspired by BBRv3')]
new+=src[src.index('static u32 andy_cwnd_gain'):src.index('static void bbr_update_model')]
body="""
int main(void) {
  unsigned long total=0;
  for(u32 base=1000;base<=240000;base+=1000)
  for(u32 p=0;p<8;p++)
  for(u32 phase=0;phase<4;phase++)
  for(u32 i=0;i<100;i++) {
    u32 r=base+(base*i)/100, e=andy_encode_rtt(r);
    struct sock s={.peak=100000,.bdp=1024,.srtt_us=r<<3};
    s.state=(struct bbr){.mode=phase,.cycle_idx=p,.min_rtt_us=base,
       .rtt_cnt=30,.bulk_now=e,.early_rtt=e&511,.early_hi=e>>9,
       .early_samples=3,.pressure=i%4,.reserve=i%16,.lt_use_bw=i%7==0};
    struct sock o=s;
    o.state.early_rtt=min(511U,r>>7);o.state.bulk_now=r>>6;
    old_gains(&o); bbr_update_gains(&s);
    assert(o.state.cwnd_gain==s.state.cwnd_gain);
    assert(o.state.pacing_gain==s.state.pacing_gain);
    total++;
  }
  printf("%lu matched non-split gain decisions\\n",total);
}
"""
with tempfile.TemporaryDirectory() as d:
 exe=d+'/eq'
 subprocess.run(['cc','-O2','-std=c11','-x','c','-','-o',exe],input=stub+old+new+body,text=True,check=True)
 subprocess.run([exe],check=True)
