/// <reference path="../pb_data/types.d.ts" />
// Public pages never require authentication or the PocketBase dashboard.
routerUse((e) => {
  if (e.request.url.path.startsWith("/account/")) {
    const h = e.response.header()
    h.set("Content-Security-Policy", "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
    h.set("Cache-Control", "no-store")
    h.set("Referrer-Policy", "no-referrer")
    h.set("X-Content-Type-Options", "nosniff")
    h.set("X-Frame-Options", "DENY")
    h.set("Permissions-Policy", "camera=(), microphone=(), geolocation=()")
  }
  return e.next()
})

// Revalidate inside the write transaction: two simultaneous submissions cannot
// both consume the same token. Verification is intentionally one-time here.
onRecordConfirmVerificationRequest((e) => {
  const originalApp = e.app
  try { originalApp.runInTransaction((tx) => {
    e.app = tx
    let fresh
    try { fresh = tx.findAuthRecordByToken(e.requestInfo().body.token, "verification") }
    catch (_) { throw new BadRequestError("account_link_invalid") }
    if (fresh.getBool("verified")) throw new BadRequestError("account_link_invalid")
    for (const key of Object.keys(fresh.fieldsData())) {
      e.record.setRaw(key, fresh.getRaw(key))
    }
    e.next()
  }) } finally { e.app = originalApp }
}, "users")

onRecordConfirmPasswordResetRequest((e) => {
  const originalApp = e.app
  try { originalApp.runInTransaction((tx) => {
    e.app = tx
    let fresh
    try { fresh = tx.findAuthRecordByToken(e.requestInfo().body.token, "passwordReset") }
    catch (_) { throw new BadRequestError("account_link_invalid") }
    // PocketBase's reset default callback closes over the ORIGINAL record
    // pointer. Refresh it in place, including raw password/token-key fields,
    // without invoking setters or replacing that pointer. This preserves a
    // profile/household change committed before this transaction acquired its
    // write lock. Keep native validation, lifecycle hooks and resend cleanup.
    for (const key of Object.keys(fresh.fieldsData())) {
      e.record.setRaw(key, fresh.getRaw(key))
    }
    e.next()
  }) } finally { e.app = originalApp }
}, "users")
