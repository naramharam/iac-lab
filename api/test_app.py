from app import metrics, observe, parse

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
print("통과: 응답 해석과 지표")
