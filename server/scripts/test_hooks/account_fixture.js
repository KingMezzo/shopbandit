// TEST ONLY: copied into a disposable container, never into production images.
migrate((app) => {
  const admin = new Record(app.findCollectionByNameOrId("_superusers"))
  admin.set("email", "account-test@example.com")
  admin.set("password", "LocalAccountTest123!x")
  app.save(admin)
  const users = app.findCollectionByNameOrId("users")
  users.authAlert.enabled = false
  app.save(users)
})
