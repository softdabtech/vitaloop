/** Google sign-in is opt-in after Mac GoTrue + callbacks are configured.
 * The public frontend must not offer a flow known to return provider_disabled.
 */
export function isGoogleAuthEnabled(envValue) {
  return envValue === 'true'
}
