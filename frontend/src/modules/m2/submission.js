// Persist BEFORE the POST. A refresh, timeout or expired login must not create a new key.
export function createSubmission({ userId, storage, send, uuid = () => crypto.randomUUID(), reactive = x => x }) {
  const storageKey = `m2Submission:${userId}`;
  let saved;
  try {
    const raw = storage.getItem(storageKey);
    saved = raw ? JSON.parse(raw) : null;
    if (saved && (saved.userId !== userId || saved.version !== 1 ||
        (saved.attempt && (!saved.attempt.key || !saved.attempt.payload?.roomId ||
        !['sending', 'unknown', 'rejected', 'success'].includes(saved.attempt.status))))) throw new Error();
  } catch { throw new Error('无法读取此账号的提交恢复信息。请保留当前标签页，核实已提交申请后再处理浏览器存储。'); }
  const state = reactive({ attempt: saved?.attempt || null, receipt: saved?.receipt || null,
    pending: false, error: '', storageWarning: '' });
  if (state.attempt?.status === 'sending') state.attempt.status = 'unknown';
  const unresolved = () => ['sending', 'unknown'].includes(state.attempt?.status);
  const persist = () => storage.setItem(storageKey, JSON.stringify({ version: 1, userId, attempt: state.attempt, receipt: state.receipt }));

  async function submit(payload) {
    if (state.pending) return null;
    state.error = '';
    const same = state.attempt && JSON.stringify(state.attempt.payload) === JSON.stringify(payload);
    if (unresolved() && !same) throw new Error('上一笔提交结果尚未确认，请先使用原申请重试。');
    if (state.attempt?.status === 'success') {
      if (same) return state.receipt;
      throw new Error('请先选择“发起另一份申请”。');
    }
    const wasUncertain = unresolved();
    const previous = state.attempt;
    if (!same) state.attempt = { key: `m2-${uuid()}`, payload: JSON.parse(JSON.stringify(payload)), status: 'sending' };
    else state.attempt.status = 'sending';
    try { persist(); } catch {
      state.attempt = previous;
      if (state.attempt) state.attempt.status = wasUncertain ? 'unknown' : 'rejected';
      throw new Error('无法保存安全重试信息，本次未发送申请。请检查浏览器存储设置。');
    }
    state.pending = true;
    try {
      const receipt = await send(state.attempt.payload, state.attempt.key);
      if (!receipt?.applicationId || receipt.applicantId !== userId || !receipt.room || !Array.isArray(receipt.stages)) {
        const error = new Error('收到的回执不完整，提交结果仍需确认。');
        error.uncertain = true;
        throw error;
      }
      state.receipt = receipt;
      state.attempt.status = 'success';
      return receipt;
    } catch (error) {
      // A rejection of a replay (e.g. revoked permissions) cannot disprove an earlier success.
      state.attempt.status = wasUncertain || error.uncertain !== false || error.code === 'IDEMPOTENCY_KEY_REUSED' ? 'unknown' : 'rejected';
      state.error = error.message;
      throw error;
    } finally {
      state.pending = false;
      try { persist(); } catch { state.storageWarning = '最新结果未能保存到当前标签页，请保留回执编号；刷新后可以原键重新确认。'; }
    }
  }
  function startNew() {
    if (state.pending || unresolved()) throw new Error('请先确认上一笔申请的提交结果。');
    const previous = state.attempt;
    state.attempt = null;
    try { persist(); } catch { state.attempt = previous; throw new Error('无法保存新申请状态，请检查浏览器存储设置。'); }
    state.error = '';
  }
  return { state, unresolved, submit, startNew };
}
