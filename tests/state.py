"""Check the actual STARTUP exit and RTT paths in isolated C fixtures."""
from pathlib import Path
import subprocess,tempfile,os
root=Path(__file__).resolve().parents[1]
src=(root/'tcp_andybbr.c').read_text()
stub=(root/'tests/check.py').read_text().split('stub = r"""')[1].split('"""')[0]
stub=stub.replace('u32 min_rtt_us,','u32 mode,round_start,loss_hi,loss_lo,clean,min_rtt_us,')

stub+="""
#define max_t(t,a,b) max((t)(a),(t)(b))
#define bbr_max_bw(sk) ((sk)->peak)
enum {BBR_STARTUP,BBR_DRAIN,BBR_PROBE_BW,BBR_PROBE_RTT};
struct rate_sample { int losses,rtt_us,acked_sacked; u32 prior_in_flight;
 bool is_app_limited,is_retrans,is_ack_delayed; };
"""
with tempfile.TemporaryDirectory() as tmp:
    helpers=src[src.index('static u32 andy_encode_rtt'):src.index('static u32 andy_cwnd_gain')]
    main="""
int main(void) {
 for(unsigned i=0;i<10;i++) {
  struct sock sk={.peak=1000,.delivered=50000,.reordering=64,.total_retrans=2001};
  struct bbr *b=&sk.state;
  struct rate_sample r={.losses=1,.prior_in_flight=1024};
  b->rtt_cnt=10;b->min_rtt_us=86000;
  if(i==1) sk.reordering=63;
  if(i==2) sk.total_retrans=2000;
  if(i==3) sk.delivered=32767;
  if(i==4) b->rtt_cnt=9;
  if(i==5) b->lt_use_bw=true;
  if(i==6) r.prior_in_flight=1023;
  if(i==7) r.losses=0;
  if(i==8) b->mode=BBR_DRAIN;
  if(i==9) sk.peak=0;
  andy_update_bulk(&sk,&r);
  assert(b->full_bw_reached==(i==0));
 }
 struct sock sk={.peak=100000,.srtt_us=66000u<<3};
 struct bbr *b=&sk.state;
 struct rate_sample r={.prior_in_flight=20,.acked_sacked=2,.rtt_us=66000};
 b->rtt_cnt=3;b->min_rtt_us=24000;
 r.is_retrans=true;andy_update_bulk(&sk,&r);assert(!b->early_samples);
 r.is_retrans=false;andy_update_bulk(&sk,&r);assert(!andy_path(b));
 andy_update_bulk(&sk,&r);assert(andy_path(b));
 b->rtt_cnt=10;b->mode=BBR_PROBE_BW;b->full_bw_reached=1;
 r.losses=100;andy_update_bulk(&sk,&r);
 r.losses=0;b->round_start=1;andy_update_bulk(&sk,&r);
 assert(b->severe && b->pressure==3 && b->reserve==4);
 for(int i=0;i<12;i++) andy_update_bulk(&sk,&r);
 assert(!b->severe && !b->pressure && !b->reserve);
 {
  struct sock f={.peak=100000,.reordering=64,.delivered=8192,
                 .total_retrans=400,.srtt_us=125000u<<3};
  struct bbr *state=&f.state;
  struct rate_sample ack={.losses=1,.prior_in_flight=2048};
  state->min_rtt_us=100000;state->rtt_cnt=10;
  andy_update_bulk(&f,&ack);assert(state->full_bw_reached);
  state->mode=BBR_PROBE_BW;state->round_start=1;
  ack.losses=0;
  andy_update_bulk(&f,&ack);assert(state->reserve==3);
  f.srtt_us=103000u<<3;
  state->round_start=0;
  for(int i=0;i<2000;i++)andy_update_bulk(&f,&ack);
  assert(state->reserve==3);
  state->round_start=1;
  for(int i=2;i>=0;i--){andy_update_bulk(&f,&ack);assert(state->reserve==i);}
  f.srtt_us=125000u<<3;
  andy_update_bulk(&f,&ack);assert(state->reserve==3);
  ack.is_app_limited=true;
  andy_update_bulk(&f,&ack);assert(!state->reserve);
  ack.is_app_limited=false;
  andy_update_bulk(&f,&ack);assert(state->reserve==3);
  ack.prior_in_flight=16;
  andy_update_bulk(&f,&ack);assert(!state->reserve);
 }
 {
  struct sock h={.peak=100000,.reordering=64,.delivered=4096,
                 .total_retrans=256,.srtt_us=125001u<<3};
  struct bbr *x=&h.state;
  struct rate_sample ack={.losses=1,.prior_in_flight=2048};
  x->min_rtt_us=100000;x->rtt_cnt=10;
  andy_update_bulk(&h,&ack);assert(!x->full_bw_reached);
  h.total_retrans++;
  h.srtt_us=108333u<<3;
  andy_update_bulk(&h,&ack);assert(!x->full_bw_reached);
  h.srtt_us+=8;
  andy_update_bulk(&h,&ack);assert(x->full_bw_reached);
  x->mode=BBR_PROBE_BW;h.delivered=12000;h.total_retrans=800;
  ack.losses=0;h.srtt_us=107000u<<3;
  andy_update_bulk(&h,&ack);assert(x->reserve==5);
  h.srtt_us=100000u<<3;x->round_start=1;
  for(int i=4;i>=0;i--){andy_update_bulk(&h,&ack);assert(x->reserve==i);}
 }
 for(int i=0; i<12; i++) {
  struct sock h={.peak=10000,.reordering=64,.delivered=2048,
                 .total_retrans=17,.srtt_us=108334u<<3};
  struct bbr *x=&h.state;
  struct rate_sample ack={.rtt_us=108334,.prior_in_flight=2048};
  x->min_rtt_us=100000;x->rtt_cnt=10;
  if(i==1)ack.is_ack_delayed=true;
  if(i==2)ack.is_app_limited=true;
  if(i==3)ack.is_retrans=true;
  if(i==4)ack.prior_in_flight--;
  if(i==5)ack.rtt_us--;
  if(i==6)h.srtt_us-=8;
  if(i==7)h.total_retrans--;
  if(i==8)h.delivered--;
  if(i==9)x->rtt_cnt--;
  if(i==10)h.reordering--;
  if(i==11)ack.rtt_us=-1;
  andy_update_bulk(&h,&ack);
  assert(x->full_bw_reached==(i==0));
 }
 puts("Retransmission exit and ACK filter checks passed");
}
"""
    binary=tmp+'/run'
    subprocess.run([os.environ.get('CC','cc'),'-std=c11','-O2','-x','c','-','-o',binary],input=stub+helpers+main,text=True,check=True)
    subprocess.run([binary],check=True)
