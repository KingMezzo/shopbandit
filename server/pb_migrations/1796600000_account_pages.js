/// <reference path="../pb_data/types.d.ts" />
// Add public confirmation pages without exposing PocketBase's admin UI.
migrate((app) => {
  const users = app.findCollectionByNameOrId("users")
  users.verificationTemplate = {
    subject: "ShopBandit · E-Mail bestätigen / Verify email",
    body: '<p>Bestätige deine E-Mail-Adresse für ShopBandit. / Verify your email address for ShopBandit.</p><p><a href="{APP_URL}/account/verify-email/#token={TOKEN}">E-Mail bestätigen / Verify email</a></p><p>Falls du diese Anfrage nicht gestellt hast, ignoriere diese Nachricht. / If you did not request this, ignore this message.</p>',
  }
  users.resetPasswordTemplate = {
    subject: "ShopBandit · Passwort zurücksetzen / Reset password",
    body: '<p>Lege ein neues ShopBandit-Passwort fest. / Set a new ShopBandit password.</p><p><a href="{APP_URL}/account/reset-password/#token={TOKEN}">Passwort zurücksetzen / Reset password</a></p><p>Dein Passwort bleibt unverändert, bis du ein neues speicherst. Falls du diese Anfrage nicht gestellt hast, ignoriere diese Nachricht. / Your password stays unchanged until you save a new one. If you did not request this, ignore this message.</p>',
  }
  app.save(users)
}, (app) => {
  const users = app.findCollectionByNameOrId("users")
  users.verificationTemplate = {subject:"Verify your {APP_NAME} email",body:'<p><a href="{APP_URL}/_/#/auth/confirm-verification/{TOKEN}">Verify email</a></p>'}
  users.resetPasswordTemplate = {subject:"Reset your {APP_NAME} password",body:'<p><a href="{APP_URL}/_/#/auth/confirm-password-reset/{TOKEN}">Reset password</a></p>'}
  app.save(users)
})
