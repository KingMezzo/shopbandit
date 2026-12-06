// TEST ONLY. Prepended to the account hook in a disposable localhost container.
// A 000_ filename alone does not determine PB 0.40.5 hook registration order.
// Reproduce a committed membership/profile edit between native token lookup
// and the confirmation write lock. Never copied into the production image.
onRecordConfirmPasswordResetRequest((e) => {
  if (e.record.getString("email") !== "a@example.com") return e.next()
  // Inject the edit only for the first, sequential reset. Later parallel
  // resets must exercise the production token lock without this fixture
  // writing an old password/token-key snapshot back over another request.
  if (e.record.getString("name") === "Concurrent profile edit") return e.next()
  let stage = "target"
  try {
    const household = e.app.findAuthRecordByEmail("users", "b@example.com").getString("household")
    if (household.length !== 15) throw new Error("fixture input")
    stage = "token_before"
    const token = e.requestInfo().body.token
    const before = e.app.findAuthRecordByToken(token, "passwordReset")
    const key = before.getString("tokenKey")
    stage = "load"
    const fresh = e.app.findRecordById("users", e.record.id)
    fresh.set("name", "Concurrent profile edit")
    fresh.set("household", household)
    stage = "save"
    e.app.save(fresh)
    stage = "token_after"
    const after = e.app.findAuthRecordByToken(token, "passwordReset")
    if (after.getString("tokenKey") !== key) throw new Error("fixture key changed")
  } catch (_) {
    // Test diagnostics contain only constant stage identifiers, never inputs.
    throw new BadRequestError("account_fixture_failure", {
      fixture: new ValidationError("fixture_" + stage, "Local fixture failed"),
    })
  }
  e.next()
}, "users")
