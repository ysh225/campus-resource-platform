import { reactive } from 'vue';

// M1-FE-01：loadSeats 是适配入口，接收筛选快照并返回座位数组。
export function createSeatQuery(loadSeats) {
  const state = reactive({ seats: null, loading: false, error: '', lastQuery: null });
  let version = 0;
  function reset() {
    version += 1;
    Object.assign(state, { seats: null, loading: false, error: '', lastQuery: null });
  }
  async function search(query) {
    const current = ++version;
    const snapshot = { ...query };
    Object.assign(state, { seats: null, loading: true, error: '', lastQuery: snapshot });
    try {
      const seats = await loadSeats({ ...snapshot });
      if (!Array.isArray(seats)) throw new Error('座位数据格式异常，请稍后重试。');
      if (current === version) state.seats = seats;
    } catch (error) {
      if (current === version) state.error = error instanceof Error ? error.message : '查询失败，请稍后重试。';
      if (current === version && !state.error) state.error = '查询失败，请稍后重试。';
    } finally {
      if (current === version) state.loading = false;
    }
  }
  function retry() {
    if (!state.loading && state.lastQuery) return search(state.lastQuery);
  }
  return { state, search, retry, reset };
}
