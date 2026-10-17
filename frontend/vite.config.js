import { defineConfig } from 'vite';
import vue from '@vitejs/plugin-vue';
export default defineConfig({plugins:[vue()],server:{proxy:{
 '/api/platform':'http://localhost:8081','/api/m1':'http://localhost:8082',
 '/api/m2':'http://localhost:8083','/api/m3':'http://localhost:8084'
}}});
