import { defineConfig, loadEnv } from 'vite'
import vue from '@vitejs/plugin-vue'

export default defineConfig(({ mode }) => ({
  base: './',
  plugins: [vue()],
  server: {
    proxy: { '/api': loadEnv(mode, '.', 'CAMPUS_').CAMPUS_API_URL || 'http://127.0.0.1:18170' },
  },
}))
