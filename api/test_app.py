from app import cached, metrics, observe, parse

assert parse({"results": [{"statement_id": 0}]}) == {}
assert parse({"results": [{"series": [{"tags": {"topic": "sensor/house1"}, "columns": ["time", "temp"], "values": [["t", 21.5]]}]}]}) == {
    "sensor/house1": {"time": "t", "temp": 21.5}}
try:
    parse({"results": [{"error": "boom"}]})
except RuntimeError:
    pass
else:
    raise SystemExit("실패: DB 오류를 정상으로 처리함")
observe(200, 0.02)
observe(200, 0.3)
m = metrics()
for line in ('_bucket{rev="dev",code="200",le="0.01"} 0', '_bucket{rev="dev",code="200",le="0.25"} 1', '_bucket{rev="dev",code="200",le="+Inf"} 2', '_count{rev="dev",code="200"} 2', '_count{rev="dev",code="503"} 0'):
    assert line in m, line
calls, state = [], {"at": -9e9}
def down():
    calls.append(1)
    raise OSError("db down")
for _ in range(5):
    try:
        cached(down, state=state)
    except RuntimeError:
        continue
    raise SystemExit("실패: DB 오류가 사라짐")
assert len(calls) == 1, "실패도 1초 동안은 다시 묻지 않는다"
state["at"] = -9e9   # 1초가 지난 셈 친다
assert cached(lambda: "ok", state=state) == "ok" == cached(down, state=state)
print("통과: 응답 해석, 지표, 캐시")
