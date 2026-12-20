#!/usr/bin/env python3
"""Pulse 自建探针 agent：纯标准库，GET /metrics 返回 JSON。PULSE_TOKEN 可选鉴权，PULSE_PORT 默认 9100。"""
import json, os, time
from http.server import BaseHTTPRequestHandler, HTTPServer
def read(p):
    try:
        with open(p) as f: return f.read()
    except Exception: return ""
def cpu():
    def snap():
        v=[int(x) for x in read("/proc/stat").splitlines()[0].split()[1:]]
        return sum(v), v[3]+v[4]
    a,ai=snap(); time.sleep(0.2); b,bi=snap()
    return round((1-(bi-ai)/max(b-a,1))*100,1)
def mem():
    d={}
    for line in read("/proc/meminfo").splitlines():
        k,v=line.split(":"); d[k]=int(v.split()[0])
    t=d.get("MemTotal",1); a=d.get("MemAvailable",0)
    return round((1-a/t)*100,1)
def disk():
    s=os.statvfs("/"); return round((1-s.f_bavail/s.f_blocks)*100,1)
def net():
    rx=tx=0
    for line in read("/proc/net/dev").splitlines()[2:]:
        name,rest=line.split(":"); 
        if name.strip()=="lo": continue
        f=rest.split(); rx+=int(f[0]); tx+=int(f[8])
    return rx,tx
last=None
class H(BaseHTTPRequestHandler):
    def do_GET(self):
        global last
        token=os.environ.get("PULSE_TOKEN","")
        if token and self.headers.get("Authorization")!="Bearer "+token:
            self.send_response(401); self.end_headers(); return
        now=time.time(); rx,tx=net(); nin=nout=0
        if last:
            dt=max(now-last[0],0.001); nin=int((rx-last[1])/dt); nout=int((tx-last[2])/dt)
        last=(now,rx,tx)
        load=os.getloadavg()
        body=json.dumps({"online":True,"cpu":cpu(),"memory":mem(),"disk":disk(),
          "load1":load[0],"load5":load[1],"load15":load[2],"net_in":nin,"net_out":nout,
          "uptime":float(read("/proc/uptime").split()[0] or 0),"os":os.uname().sysname+" "+os.uname().release}).encode()
        self.send_response(200); self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self,*a): pass
if __name__=="__main__":
    HTTPServer(("0.0.0.0",int(os.environ.get("PULSE_PORT","9100"))),H).serve_forever()
