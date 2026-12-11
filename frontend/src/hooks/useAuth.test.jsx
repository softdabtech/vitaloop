import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { act, renderHook } from '@testing-library/react'
import { useAuth } from './useAuth.js'

const { mockSignup } = vi.hoisted(() => ({
  mockSignup: vi.fn(),
}))

vi.mock('../lib/supabase.js', () => ({
  hasSupabaseConfig: true,
  supabase: {
    auth: {
      signUp: mockSignup,
      getSession: vi.fn(async () => ({ data: { session: null }, error: null })),
      onAuthStateChange: vi.fn(() => ({ data: { subscription: { unsubscribe() {} } } })),
    },
  },
}))

describe('Mac PROD future-user email signup handoff', () => {
  beforeEach(() => {
    mockSignup.mockReset()
    mockSignup.mockResolvedValue({ data: { user: { id: 'synthetic-new-user' }, session: null }, error: null })
  })
  afterEach(() => vi.restoreAllMocks())

  it('passes signup attribution and canonical return URL to Auth', async () => {
    const { result, unmount } = renderHook(() => useAuth())
    await act(async () => {
      await result.current.signUpWithEmail('synthetic@example.com', 'TestPassword!123', {
        emailRedirectTo: 'https://app.vitaloop.today/auth/confirmation?returnUrl=%2Fsubscription%3Fsource%3Dsignup',
        data: { qa_test_user: true, campaign_source: 'signup_test' },
      })
    })
    expect(mockSignup).toHaveBeenCalledWith({
      email: 'synthetic@example.com',
      password: 'TestPassword!123',
      options: {
        emailRedirectTo: 'https://app.vitaloop.today/auth/confirmation?returnUrl=%2Fsubscription%3Fsource%3Dsignup',
        data: { qa_test_user: true, campaign_source: 'signup_test' },
      },
    })
    unmount()
  })

  it('does not fabricate user metadata on ordinary signup', async () => {
    const { result, unmount } = renderHook(() => useAuth())
    await act(async () => {
      await result.current.signUpWithEmail('new-user@example.com', 'TestPassword!123', {
        emailRedirectTo: 'https://app.vitaloop.today/auth/confirmation',
      })
    })
    expect(mockSignup.mock.calls[0][0].options).toEqual({
      emailRedirectTo: 'https://app.vitaloop.today/auth/confirmation',
    })
    unmount()
  })
})
