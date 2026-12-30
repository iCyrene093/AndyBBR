"""Run the shipping gain code, including the phase and RTT guards."""
from pathlib import Path
import os,subprocess,tempfile
root=Path(__file__).resolve().parents[1]
src=(root/'tcp_andybbr.c').read_text()
stub=(root/'tests/check.py').read_text().split('stub = r"""')[1].split('"""')[0]
stub=stub.replace('u32 min_rtt_us,','u32 mode,cycle_idx,pacing_gain,cwnd_gain,min_rtt_us,')
stub+="""
#define max_t(t,a,b) max((t)(a),(t)(b))
#define WARN_ONCE(a,b,c) assert(0)
enum {BBR_STARTUP,BBR_DRAIN,BBR_PROBE_BW,BBR_PROBE_RTT};
static const u32 bbr_high_gain=739,bbr_drain_gain=88;
static const u32 bbr_pacing_gain[]={320,192,256,256,256,256,256,256};
"""
body="""
int main(void) {
 struct sock s={.delivered=50000,.total_retrans=3000,.reordering=300,.peak=100000,.bdp=1024};
 struct bbr *b=&s.state;
 b->mode=BBR_PROBE_BW;b->rtt_cnt=30;
 for (u32 base=1000;base<=300000;base+=1000) {
    b->min_rtt_us=base;
    for(u32 i=0;i<8;i++) {
      b->cycle_idx=i;
      u32 previous=bbr_pacing_gain[i];
      for(u32 j=0;j<201;j++) {
        s.srtt_us=(base+base*j/100)<<3;
        bbr_update_gains(&s);
        if(!j) assert(b->pacing_gain==bbr_pacing_gain[i]);
        assert(b->pacing_gain>=128 && b->pacing_gain<=previous);
        assert(b->cwnd_gain==512);
        previous=b->pacing_gain;
      }
      s.srtt_us=base<<3;bbr_update_gains(&s);
      assert(b->pacing_gain==bbr_pacing_gain[i]);
    }
 }
 b->cycle_idx=0;b->min_rtt_us=54000;s.srtt_us=84000<<3;
 bbr_update_gains(&s);assert(b->pacing_gain<256);
 b->lt_use_bw=1;bbr_update_gains(&s);assert(b->pacing_gain==256);
 b->lt_use_bw=0;
 s.reordering=3;bbr_update_gains(&s);assert(b->pacing_gain==320);
 s.reordering=300;s.total_retrans=0;bbr_update_gains(&s);assert(b->pacing_gain==320);
 s.total_retrans=3000;b->min_rtt_us=~0U;bbr_update_gains(&s);assert(b->pacing_gain==320);
 b->min_rtt_us=0;bbr_update_gains(&s);assert(b->pacing_gain==320);
 b->min_rtt_us=54000;
 s.srtt_us=~0U;bbr_update_gains(&s);assert(b->pacing_gain>=128);
 for(u32 i=0;i<4;i++) {
  b->mode=i;bbr_update_gains(&s);
  if(i==BBR_STARTUP)assert(b->pacing_gain==739);
  if(i==BBR_DRAIN)assert(b->pacing_gain==88);
  if(i==BBR_PROBE_RTT)assert(b->pacing_gain==256);
 }
 b->mode=BBR_PROBE_BW;b->cycle_idx=2;b->min_rtt_us=100000;
 s.srtt_us=101000u<<3;
 for(u32 i=0;i<=3;i++){
   b->reserve=i;bbr_update_gains(&s);assert(b->pacing_gain==256-12*i);
 }
 b->reserve=5;s.srtt_us=100000u<<3;bbr_update_gains(&s);assert(b->pacing_gain==196);
 s.total_retrans=5000;bbr_update_gains(&s);assert(b->pacing_gain==156);
 b->delivered_bw=15000;bbr_update_gains(&s);assert(b->pacing_gain==128);
 b->delivered_bw=0;b->reserve=0;s.total_retrans=3000;
 b->reserve=0;s.srtt_us=110000u<<3;b->delivered_bw=50000;
 bbr_update_gains(&s);assert(b->pacing_gain==136);
 b->delivered_bw=1;bbr_update_gains(&s);assert(b->pacing_gain==128);
 b->delivered_bw=0;s.srtt_us=101000u<<3;
 bbr_update_gains(&s);assert(b->pacing_gain==256);
 b->cycle_idx=0;s.total_retrans=200;
 s.srtt_us=140000u<<3;bbr_update_gains(&s);assert(b->pacing_gain==248);
 s.srtt_us=120000u<<3;bbr_update_gains(&s);assert(b->pacing_gain==256);
 s.srtt_us=110000u<<3;bbr_update_gains(&s);assert(b->pacing_gain==320);
 s.total_retrans=0;s.srtt_us=140000u<<3;
 bbr_update_gains(&s);assert(b->pacing_gain==320);
 u32 t=andy_encode_rtt(36000);
 b->early_samples=3;b->early_rtt=t&511;b->early_hi=t>>9;b->bulk_now=t;
 b->min_rtt_us=14000;b->full_bw_reached=1;s.srtt_us=36000u<<3;
 s.bdp=256;bbr_update_gains(&s);assert(b->qualified && b->pacing_gain==266);
 b->reserve=1;bbr_update_gains(&s);assert(b->pacing_gain==260);
 b->reserve=0;s.bdp=64;bbr_update_gains(&s);assert(b->qualified && b->pacing_gain==320);
 s.srtt_us=40000u<<3;bbr_update_gains(&s);assert(b->pacing_gain==266);
 b->pressure=1;bbr_update_gains(&s);assert(!b->qualified && b->cwnd_gain==512);
 puts("Passed pacing guards and 482400 gain checks");
}
"""
helpers=src[src.index('static u32 andy_encode_rtt'):src.index('/* Inspired by BBRv3')]
helpers+=src[src.index('static u32 andy_cwnd_gain'):src.index('static void bbr_update_model')]
with tempfile.TemporaryDirectory() as d:
    cc=os.getenv('CC','cc')
    subprocess.run([cc,'-O2','-std=c11','-x','c','-','-o',d+'/q'],input=stub+helpers+body,check=True,text=True)
    subprocess.run([d+'/q'],check=True)
