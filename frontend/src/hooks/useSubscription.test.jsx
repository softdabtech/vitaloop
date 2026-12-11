import { describe, expect, it, vi } from 'vitest'
import { renderHook } from '@testing-library/react'
import { useSubscription } from './useSubscription.js'

const { auth, query, dashboard } = vi.hoisted(() => ({
  auth: vi.fn(),
  query: vi.fn(),
  dashboard: vi.fn(),
}))

vi.mock('./useAuth.js', () => ({ useAuth: auth }))
vi.mock('./useQueries.js', () => ({
  useUserEntitlements: query,
  useDashboardSummary: dashboard,
}))

describe('new EN account subscription state isolation', () => {
  it('never reuses the previous authenticated account query key', () => {
    auth.mockReturnValueOnce({ user: { id: 'new-essential-user' }, loading: false })
      .mockReturnValueOnce({ user: { id: 'new-nutritionist-user' }, loading: false })
    query.mockReturnValue({ data: { is_premium: false, billing_status: 'free', plan_key: 'free' }, isLoading: false })
    dashboard.mockReturnValue({ data: { stats: { total_uploads: 0 } }, isLoading: false })

    const first = renderHook(() => useSubscription())
    expect(query).toHaveBeenLastCalledWith({ userId: 'new-essential-user', enabled: true })
    first.unmount()

    const second = renderHook(() => useSubscription())
    expect(query).toHaveBeenLastCalledWith({ userId: 'new-nutritionist-user', enabled: true })
    second.unmount()
  })

  it('keeps plan selection loading until the signed-in user is resolved', () => {
    auth.mockReturnValue({ user: null, loading: true })
    query.mockReturnValue({ data: null, isLoading: false })
    dashboard.mockReturnValue({ data: null, isLoading: false })

    const { result, unmount } = renderHook(() => useSubscription())
    expect(query).toHaveBeenCalledWith({ userId: null, enabled: false })
    expect(result.current.loading).toBe(true)
    unmount()
  })
})
