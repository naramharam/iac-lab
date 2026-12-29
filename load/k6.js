// 초당 요청 수(RATES)를 단계별로 올리며 성공률과 응답 시간을 잰다. 예: RATES=50,100,200 SECONDS=20
import http from 'k6/http';
const rates = __ENV.RATES.split(',').map(Number), sec = Number(__ENV.SECONDS);
const scenarios = {}, thresholds = {};
rates.forEach((rate, i) => {
  const name = `r${i}`;
  scenarios[name] = { executor: 'constant-arrival-rate', rate, timeUnit: '1s', duration: `${sec}s`, startTime: `${i * (sec + 5)}s`, preAllocatedVUs: 50, maxVUs: 300, gracefulStop: '5s' };
  for (const m of ['http_req_duration', 'http_req_failed', 'http_reqs']) thresholds[`${m}{scenario:${name}}`] = [];   // 단계별 집계를 남기기 위한 빈 기준
});
export const options = { scenarios, thresholds, noConnectionReuse: true, summaryTrendStats: ['med', 'p(99)'] };   // 연결을 재사용하면 한 파드에 몰린다
export default () => http.get('http://api:8000/sensors', { timeout: '5s' });
export const handleSummary = ({ metrics }) => ({ stdout: rates.map((rate, i) => {
  const v = (m) => (metrics[`${m}{scenario:r${i}}`] || { values: {} }).values, n = v('http_reqs').count || 0;
  return `목표 ${rate}/s | 처리 ${(n / sec).toFixed(0)}/s | 요청 ${n} | 실패 ${Math.round((v('http_req_failed').rate || 0) * n)} | 중간값 ${(v('http_req_duration').med || 0).toFixed(0)}ms | 99% ${(v('http_req_duration')['p(99)'] || 0).toFixed(0)}ms`;
}).join('\n') + '\n' });
