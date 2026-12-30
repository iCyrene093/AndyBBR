"""Compare how each source handles a plateau in the first small flight."""
import tempfile, subprocess, os, sys
from pathlib import Path
root=Path(__file__).resolve().parent
env=r"""
#include <stdint.h>
#include <stdbool.h>
#include <assert.h>
#include <stdio.h>
typedef uint32_t u32;
typedef uint64_t u64;
#define BBR_SCALE 8
#define BBR_UNIT (1U<<BBR_SCALE)
struct bbr {u32 full_bw,full_bw_cnt,full_bw_reached,delivered_bw,round_start;};
struct sock {struct bbr b;u32 peak;};
struct rate_sample {bool is_app_limited;};
#define inet_csk_ca(sk) (&(sk)->b)
#define bbr_max_bw(sk) ((sk)->peak)
#define bbr_full_bw_reached(sk) ((sk)->b.full_bw_reached)
"""
body=r"""
int main(void){
 struct sock sk={.b={.round_start=1},.peak=500};
 struct rate_sample ack={.is_app_limited=1};
 for(int i=0;i<8;i++)bbr_check_full_bw_reached(&sk,&ack);
 assert(!sk.b.full_bw_reached && !sk.b.full_bw_cnt);
 ack.is_app_limited=0;
 bbr_check_full_bw_reached(&sk,&ack);
 assert(!sk.b.full_bw_reached);
 for(int i=0;i<2;i++)bbr_check_full_bw_reached(&sk,&ack);
 assert(!sk.b.full_bw_reached && sk.b.full_bw_cnt==2);
 struct sock growth=sk;
 growth.peak=625;
 bbr_check_full_bw_reached(&growth,&ack);
 assert(!growth.b.full_bw_reached && !growth.b.full_bw_cnt);
 bbr_check_full_bw_reached(&sk,&ack);
 assert(sk.b.full_bw_reached);
 puts("Plateau and application-limited ACK guards passed");
}
"""
for path in [Path(sys.argv[1]),root.parent/'tcp_andybbr.c']:
 src=path.read_text()
 fn=src[src.index("static void bbr_check_full_bw_reached("):src.index("/* If pipe is probably full, drain")]
 const='\n'.join(line for line in src.splitlines() if line.startswith('static const u32 bbr_full_bw_'))
 with tempfile.TemporaryDirectory() as d:
  subprocess.run([os.getenv('CC','cc'),'-x','c','-std=c11','-','-o',d+'/test'],input=env+const+'\n'+fn+body,text=True,check=True)
  subprocess.run([d+'/test'],check=True)
