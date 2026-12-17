import { computed, onUnmounted, ref } from 'vue'
import { campusDate, type CampusTime } from '../api'

const hourFormat = new Intl.DateTimeFormat('en-GB', { timeZone: 'Asia/Shanghai', hour: '2-digit', hourCycle: 'h23' })
const deadlineFormat = new Intl.DateTimeFormat('zh-CN', { timeZone: 'Asia/Shanghai', timeStyle: 'medium', hourCycle: 'h23' })

export function deadlineLabel(deadline: string) {
  return deadlineFormat.format(Date.parse(deadline))
}

export function useSeatClock() {
  const clock = ref<CampusTime | null>(null)
  const now = ref(0)
  const hourStart = computed(() => Math.floor(now.value / 3600000) * 3600000)
  const today = computed(() => campusDate(new Date(hourStart.value)))
  const hour = computed(() => Number(hourFormat.format(hourStart.value)))
  let timer: number | undefined

  function sync(time: CampusTime) {
    window.clearInterval(timer)
    clock.value = time
    const instant = Date.parse(time.now)
    const readAt = performance.now()
    now.value = instant
    if (!time.fixed) {
      timer = window.setInterval(() => { now.value = instant + (performance.now() - readAt) }, 1000)
    }
  }
  onUnmounted(() => window.clearInterval(timer))
  return { clock, now, today, hour, sync }
}
