import { useUserEntitlements, useDashboardSummary } from './useQueries.js'
import { useAuth } from './useAuth.js'

export function useSubscription() {
  // A newly signed-up customer must never inherit the previous browser user's
  // cached paid state on the plan selection page.
  const { user, loading: authLoading } = useAuth()
  const { data, isLoading, error, refetch } = useUserEntitlements({
    userId: user?.id ?? null,
    enabled: !authLoading && Boolean(user?.id),
  })
  // uploadLimit alone is just the free-tier cap, not how many analyses are
  // actually left — dashboard-summary's stats.total_uploads is the same
  // per-user lab_uploads count the backend quota check itself is built on
  // (see supabase_service.get_user_upload_count, "used for freemium
  // gating"), so it's reused here rather than adding a new endpoint.
  const { data: dashboardSummary, isLoading: dashboardLoading } = useDashboardSummary()
  const resolved = data || {}
  const premium = Boolean(resolved.is_premium)
  const uploadLimit = resolved.features?.upload_limit ?? (premium ? Infinity : 1)
  const uploadCount = Number(dashboardSummary?.stats?.total_uploads || 0)
  const uploadsRemaining = uploadLimit === Infinity ? Infinity : Math.max(0, uploadLimit - uploadCount)

  return {
    subStatus: String(resolved.billing_status || 'free').toLowerCase(),
    isActive: premium,
    isPremium: premium,
    uploadCount,
    uploadLimit,
    uploadsRemaining,
    planName: resolved.plan_key || null,
    // Subscription access is determined by the entitlement response. The
    // dashboard summary only supplies an informational free-tier usage count;
    // it must not keep subscription management unavailable when that separate
    // endpoint is slow or unavailable.
    loading: authLoading || isLoading,
    usageLoading: dashboardLoading,
    error,
    refresh: refetch,
  }
}
