<script setup lang="ts">
import { ref } from 'vue'
import { ApiError, explain, post, type User } from '../api'

defineProps<{ sessionMessage: string }>()
const emit = defineEmits<{ signedIn: [user: User] }>()
const username = ref('')
const password = ref('')
const busy = ref(false)
const error = ref('')
async function login() {
  if (busy.value) return
  busy.value = true
  error.value = ''
  try {
    const user = await post<User>('/login', new URLSearchParams({ username: username.value.trim(), password: password.value }))
    emit('signedIn', user)
  } catch (e) {
    error.value = e instanceof ApiError && e.status === 401 ? '账号或密码有误，请重新输入。' : explain(e)
  } finally {
    busy.value = false
  }
}
</script>
<template>
  <main class="login-layout">
    <section class="login-card">
      <div class="login-photo" aria-hidden="true"></div>
      <div class="login-column">
        <h1>账号登录</h1>
        <form class="login-form" @submit.prevent="login">
          <label>校园账号<input v-model="username" name="username" required autocomplete="username" autocapitalize="none" spellcheck="false" /></label>
          <label>密码<input v-model="password" name="password" type="password" required autocomplete="current-password" /></label>
          <p v-if="error || sessionMessage" role="alert" class="alert">{{ error || sessionMessage }}</p>
          <button class="primary" type="submit" :disabled="busy">{{ busy ? '登录中…' : '登录' }}</button>
        </form>
      </div>
    </section>
  </main>
</template>
