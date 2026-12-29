from app import parse

H = ",result,table,_time,_value,_field,topic\r\n"
assert parse("") == {}
assert parse(H + ",,0,2026-01-01T00:00:00Z,21.5,temp,sensor/house1\r\n\r\n" + H + ",,1,2026-01-01T00:00:00Z,40,hum,sensor/house1\r\n") == {
    "sensor/house1": {"temp": 21.5, "hum": 40.0, "time": "2026-01-01T00:00:00Z"}}
try:
    parse("error,reference\r\nboom,1\r\n")
except RuntimeError:
    print("통과: 응답 해석")
else:
    raise SystemExit("실패: DB 오류를 정상으로 처리함")
