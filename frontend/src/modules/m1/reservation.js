import { reactive } from 'vue';

// M1-FE-02：创建适配器返回后端预约摘要，至少包含 id。
export function createReservation(create) {
  const state = reactive({ selected: null, pending: false, error: '', uncertain: false, result: null });
  function select(seat, query) {
    if (state.pending || state.uncertain || seat.available !== true || !seat.seatId || !query) return;
    Object.assign(state, { selected: { ...seat, startTime: query.startTime, endTime: query.endTime }, error: '', result: null });
  }
  function clear() {
    if (!state.pending) state.selected = null;
  }
  async function submit() {
    if (!state.selected || state.pending || state.uncertain) return;
    const selected = state.selected;
    if (Date.parse(selected.startTime) <= Date.now()) {
      state.error = '开始时间已过，请重新查询座位。';
      return;
    }
    state.pending = true;
    state.error = '';
    try {
      const result = await create({ seatId: selected.seatId, startTime: selected.startTime, endTime: selected.endTime });
      if (!result || !result.id) throw new Error('预约响应不完整，请查看我的预约确认结果。');
      state.result = result;
      state.selected = null;
    } catch (error) {
      // 接口适配器仅在确定服务端未创建预约时设置 definitive=true。
      state.uncertain = error?.definitive !== true;
      state.error = state.uncertain
        ? '预约结果待确认，请先查看我的预约，勿重复提交。'
        : (error.message || '预约失败，请重新查询后再试。');
      if (!state.uncertain) state.selected = null;
    } finally {
      state.pending = false;
    }
  }
  return { state, select, clear, submit };
}
