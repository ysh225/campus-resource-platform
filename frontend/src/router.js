import {createRouter,createWebHistory} from 'vue-router';
import Home from './platform/Home.vue';
import Login from './platform/Login.vue';
import M1 from './modules/m1/Index.vue';
import M2 from './modules/m2/Index.vue';
import M3 from './modules/m3/Index.vue';
import m3Routes from './modules/m3/routes.js';
export default createRouter({history:createWebHistory(),routes:[
 {path:'/',component:Home},{path:'/login',component:Login},
 {path:'/m1',component:M1},{path:'/m2',component:M2},
 {path:'/m3',component:M3,children:m3Routes}
]});
