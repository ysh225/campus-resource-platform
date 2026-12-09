<script setup lang="ts">
import { roomAddress, type RoomLocation } from '../rooms'

withDefaults(defineProps<{
  roomName: string
  location: RoomLocation
  seatLabel?: string
  status: string
  tone: 'neutral' | 'pending' | 'active' | 'success' | 'warning' | 'danger'
  heading?: 'h2' | 'h3'
}>(), { heading: 'h3' })
</script>

<template>
  <header class="record-heading">
    <div class="record-place">
      <component :is="heading">{{ roomName }}</component>
      <p v-if="location.building || seatLabel" class="record-location">
        <span v-if="location.building">{{ roomAddress(location) }}</span>
        <span v-if="seatLabel" class="record-seat">座位 {{ seatLabel }}</span>
      </p>
    </div>
    <span class="record-status" :data-tone="tone">{{ status }}</span>
  </header>
</template>
