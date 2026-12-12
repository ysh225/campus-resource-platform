// @vitest-environment happy-dom

import { describe, expect, it } from 'vitest'

describe('frontend test environment', () => {
  it('provides a DOM and runs tests', () => {
    const element = document.createElement('div')
    element.textContent = 'ready'
    expect(element.textContent).toBe('ready')
  })
})
