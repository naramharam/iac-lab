"""센서별 최근 값을 돌려주는 조회 API. 표준 라이브러리만 쓴다.  GET /sensors, /healthz"""
import csv, json, os, signal, sys, threading, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

QUERY = '''from(bucket:"sensor") |> range(start:-5m) |> filter(fn:(r)=>r._measurement=="env")
  |> group(columns:["topic","_field"]) |> sort(columns:["_time"]) |> last()'''


def parse(text):
    """InfluxDB CSV -> {토픽: {필드: 값, time: 시각}}. 빈 줄 다음에는 새 헤더가 온다."""
    sensors, header = {}, None
    for row in csv.reader(text.splitlines()):
        if not row:
            header = None
        elif header is None:
            header = row
        else:
            r = dict(zip(header, row))
            if "error" in r:
                raise RuntimeError(r["error"])
            sensors.setdefault(r["topic"], {}).update({r["_field"]: float(r["_value"]), "time": r["_time"]})
    return sensors


def latest():
    req = urllib.request.Request(
        os.environ.get("INFLUX_URL", "http://influxdb:8086") + "/api/v2/query?org=lab", QUERY.encode(),
        {"Authorization": "Token " + os.environ["INFLUX_TOKEN"], "Content-Type": "application/vnd.flux", "Accept": "application/csv"})
    with urllib.request.urlopen(req, timeout=3) as res:
        return parse(res.read().decode())


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/healthz":   # DB 장애로 API까지 재시작되지 않게 DB는 보지 않는다
            self.reply(200, {"status": "ok", "version": os.environ.get("VERSION", "dev")})
        elif self.path == "/sensors":
            try:
                self.reply(200, latest())
            except Exception as e:   # 자세한 원인은 로그에만 남긴다
                print("query failed:", repr(e), file=sys.stderr, flush=True)
                self.reply(503, {"error": "database unavailable"})
        else:
            self.reply(404, {"error": "not found"})

    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        if self.path != "/healthz":
            super().log_message(*args)


if __name__ == "__main__":
    server = ThreadingHTTPServer(("", 8000), Handler)
    server.daemon_threads = False   # 종료할 때 처리 중인 요청은 끝낸다
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
    server.serve_forever()
    server.server_close()
