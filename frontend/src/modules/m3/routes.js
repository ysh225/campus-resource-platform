import CreateTicket from './pages/CreateTicket.vue';
import MyTickets from './pages/MyTickets.vue';
import TicketDetail from './pages/TicketDetail.vue';
import AssignedTickets from './pages/AssignedTickets.vue';
import TicketManagement from './pages/TicketManagement.vue';

export default [
 {path:'create',name:'m3-ticket-create',component:CreateTicket},
 {path:'mine',name:'m3-ticket-mine',component:MyTickets},
 {path:'tickets/:ticketId',name:'m3-ticket-detail',component:TicketDetail,props:true},
 {path:'assigned',name:'m3-ticket-assigned',component:AssignedTickets},
 {path:'manage',name:'m3-ticket-manage',component:TicketManagement}
];
