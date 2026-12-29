"""센서별 최근 값을 돌려주는 조회 API. 표준 라이브러리만 쓴다.  GET /sensors, /healthz, /metrics"""
import base64, json, os, signal, sys, threading, time, urllib.parse, urllib.request
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

QUERY = 'SELECT "temp","humid" FROM "env" WHERE time > now()-5m GROUP BY "topic" ORDER BY time DESC LIMIT 1'
BUCKETS = (0.01, 0.05, 0.1, 0.25, 0.5, 1, 3, float("inf"))
METRIC = "api_request_duration_seconds"
REV = os.environ.get("REV", "dev")   # 배포 버전별로 지표를 나눠 새 버전만 따로 본다
lock = threading.Lock()
counts, sums = Counter(), Counter({200: 0, 503: 0})   # 0부터 시작해야 첫 오류도 증가로 잡힌다


def observe(code, seconds):
    with lock:
        sums[code] += seconds
        for le in BUCKETS:
            counts[code, le] += seconds <= le


def metrics():
    """/sensors 요청만 센다. 상태 확인 요청이 섞이면 성공률이 실제보다 좋아 보인다."""
    out = [f"# TYPE {METRIC} histogram"]
    with lock:
        for code, total in sums.items():
            for le in BUCKETS:
                out.append(f'{METRIC}_bucket{{rev="{REV}",code="{code}",le="{"+Inf" if le == float("inf") else le}"}} {counts[code, le]}')
            out.append(f'{METRIC}_sum{{rev="{REV}",code="{code}"}} {total}')
            out.append(f'{METRIC}_count{{rev="{REV}",code="{code}"}} {counts[code, float("inf")]}')
    return "\n".join(out) + "\n"


def parse(body):
    """InfluxDB 응답 -> {토픽: {time, temp, humid}}. 조회 오류도 200으로 오므로 직접 확인한다."""
    result = body["results"][0]
    if "error" in result:
        raise RuntimeError(result["error"])
    return {s["tags"]["topic"]: dict(zip(s["columns"], s["values"][0])) for s in result.get("series", [])}


def latest():
    # 읽기 전용 계정. 최대 3초만 기다린다
    req = urllib.request.Request(
        os.environ.get("INFLUX_URL", "http://influxdb:8086") + "/query?" + urllib.parse.urlencode({"db": "sensor", "q": QUERY}),
        headers={"Authorization": "Basic " + base64.b64encode(f"api-reader:{os.environ['INFLUX_READ_PASSWORD']}".encode()).decode()})
    with urllib.request.urlopen(req, timeout=3) as res:
        return parse(json.load(res))


def cached(fetch, ttl=1, state={"at": -9e9}, lock=threading.Lock()):
    """1초에 한 번만 DB에 묻는다. 센서 값은 10초마다 바뀐다. 실패도 1초 기억해, DB가 느릴 때 요청이 줄줄이 기다리지 않게 한다."""
    with lock:
        if time.monotonic() - state["at"] > ttl:
            try:
                state.update(value=fetch(), error=None)
            except Exception as e:
                state["error"] = e
                print("query failed:", repr(e), file=sys.stderr, flush=True)
            state["at"] = time.monotonic()
        if state["error"]:
            raise RuntimeError("database unavailable")
        return state["value"]


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/healthz":   # DB 장애로 API까지 재시작되지 않게 DB는 보지 않는다
            self.reply(200, {"status": "ok", "version": os.environ.get("VERSION", "dev")})
        elif self.path == "/metrics":
            self.reply(200, metrics(), "text/plain; version=0.0.4")
        elif self.path == "/sensors":
            start = time.monotonic()
            try:
                code, body = 200, cached(latest)
            except Exception:   # 자세한 원인은 로그에만 남긴다
                code, body = 503, {"error": "database unavailable"}
            observe(code, time.monotonic() - start)
            self.reply(code, body)
        else:
            self.reply(404, {"error": "not found"})

    def reply(self, code, body, kind="application/json"):
        data = (body if isinstance(body, str) else json.dumps(body)).encode()
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        if self.path not in ("/healthz", "/metrics", "/sensors"):   # 요청 수는 지표로 본다
            super().log_message(*args)


if __name__ == "__main__":
    server = ThreadingHTTPServer(("", 8000), Handler)
    server.daemon_threads = False   # 종료할 때 처리 중인 요청은 끝낸다
    signal.signal(signal.SIGTERM, lambda *_: threading.Thread(target=server.shutdown).start())
    server.serve_forever()
    server.server_close()
