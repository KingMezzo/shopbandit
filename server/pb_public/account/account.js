"use strict";
(() => {
  // Read once, before rendering or making requests. Never persist credentials.
  const fragment = new URLSearchParams(location.hash.slice(1));
  let token = fragment.get("token") || "";
  history.replaceState(null, "", location.pathname);
  const reset = location.pathname.endsWith("/reset-password/");
  const knownPage = reset || location.pathname.endsWith("/verify-email/");
  const tokenPresent = knownPage && /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(token) && token.length <= 8192;
  if (!tokenPresent) token = "";
  const strings = {
    de: { account:"Account", verifyTitle:"E-Mail bestätigen", resetTitle:"Passwort zurücksetzen", verifyExplain:"Bestätige deine E-Mail-Adresse für ShopBandit.", resetExplain:"Lege ein neues Passwort für deinen ShopBandit-Account fest.", verifyAction:"E-Mail bestätigen", resetAction:"Passwort speichern", password:"Neues Passwort", confirm:"Passwort wiederholen", rules:"Mindestens 8 Zeichen, Groß- und Kleinbuchstabe, Ziffer und Sonderzeichen.", invalid:"Dieser Link ist ungültig, abgelaufen oder wurde bereits verwendet. Fordere in ShopBandit einen neuen Link an.", busy:"Wird bestätigt …", offline:"Der Server ist gerade nicht erreichbar. Prüfe deine Verbindung und versuche es erneut.", limited:"Zu viele Anfragen. Bitte warte einen Moment und versuche es erneut.", mismatch:"Die Passwörter stimmen nicht überein.", weak:"Das Passwort erfüllt die angegebenen Regeln nicht.", generic:"Die Anfrage konnte nicht abgeschlossen werden. Bitte versuche es später erneut.", verified:"Deine E-Mail-Adresse wurde bestätigt.", changed:"Dein Passwort wurde geändert.", verifyFinish:"Du kannst zu ShopBandit zurückkehren. Die Bestätigung erscheint beim nächsten Aktualisieren.", resetFinish:"Öffne ShopBandit und melde dich mit deinem neuen Passwort erneut an. Nicht synchronisierte Änderungen bleiben auf deinem Gerät geschützt.", footer:"Sicherer Accountzugang · Keine Weitergabe an Drittanbieter" },
    en: { account:"Account", verifyTitle:"Verify email", resetTitle:"Reset password", verifyExplain:"Confirm your email address for ShopBandit.", resetExplain:"Choose a new password for your ShopBandit account.", verifyAction:"Verify email", resetAction:"Save password", password:"New password", confirm:"Repeat password", rules:"At least 8 characters, an uppercase and lowercase letter, a number, and a special character.", invalid:"This link is invalid, expired, or has already been used. Request a new link in ShopBandit.", busy:"Confirming …", offline:"The server cannot be reached right now. Check your connection and try again.", limited:"Too many requests. Please wait a moment and try again.", mismatch:"The passwords do not match.", weak:"The password does not meet the requirements above.", generic:"The request could not be completed. Please try again later.", verified:"Your email address has been verified.", changed:"Your password has been changed.", verifyFinish:"You can return to ShopBandit. Your verification appears after the next refresh.", resetFinish:"Open ShopBandit and sign in again with your new password. Unsynced changes remain protected on your device.", footer:"Secure account access · No third-party requests" }
  };
  const $ = (id) => document.getElementById(id);
  let lang = navigator.language.toLowerCase().startsWith("de") ? "de" : "en";
  let state = tokenPresent ? "ready" : "invalid";
  let busy = false;
  function render() {
    const t = strings[lang];
    document.documentElement.lang = lang;
    document.title = `ShopBandit · ${reset ? t.resetTitle : t.verifyTitle}`;
    $("eyebrow").textContent = t.account;
    $("title").textContent = reset ? t.resetTitle : t.verifyTitle;
    $("explain").textContent = reset ? t.resetExplain : t.verifyExplain;
    $("password-label").textContent = t.password;
    $("confirm-label").textContent = t.confirm;
    $("rules").textContent = t.rules;
    $("footer").textContent = t.footer;
    $("password-fields").hidden = !reset;
    $("account-form").hidden = ["invalid", "verified", "changed"].includes(state);
    $("submit").disabled = busy;
    $("submit").textContent = busy ? t.busy : reset ? t.resetAction : t.verifyAction;
    $("status").textContent = state === "ready" ? "" : t[state];
    $("status").dataset.error = String(!["ready", "verified", "changed"].includes(state));
    $("finish").hidden = !["verified", "changed"].includes(state);
    $("finish").textContent = reset ? t.resetFinish : t.verifyFinish;
    document.querySelectorAll("[data-language]").forEach((button) => button.setAttribute("aria-pressed", String(button.dataset.language === lang)));
  }
  document.querySelectorAll("[data-language]").forEach((button) => button.addEventListener("click", () => { lang = button.dataset.language; render(); }));
  $("account-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    if (busy || !token) return;
    const body = { token };
    if (reset) {
      const pw = $("password").value;
      if (pw !== $("confirm").value) { state = "mismatch"; render(); return; }
      if (pw.length < 8 || pw.length > 255 || !/[A-Z]/.test(pw) || !/[a-z]/.test(pw) || !/[0-9]/.test(pw) || !/[^A-Za-z0-9]/.test(pw)) { state = "weak"; render(); return; }
      body.password = pw;
      body.passwordConfirm = pw;
    }
    busy = true;
    render();
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), 15000);
    try {
      const response = await fetch(`/api/collections/users/confirm-${reset ? "password-reset" : "verification"}`, { method:"POST", headers:{"Content-Type":"application/json"}, body:JSON.stringify(body), credentials:"omit", cache:"no-store", referrerPolicy:"no-referrer", redirect:"error", signal:controller.signal });
      if (response.status === 204) { state = reset ? "changed" : "verified"; token = ""; $("password").value = ""; $("confirm").value = ""; }
      else if (response.status === 400) {
        // Map only known field names to local copy; never render server text.
        // A password-policy failure does not consume an otherwise valid link.
        let fields = {};
        try { fields = (await response.json()).data || {}; } catch (_) { /* generic invalid-link response */ }
        if (reset && !fields.token && (fields.password || fields.passwordConfirm)) {
          state = fields.password ? "weak" : "mismatch";
        } else { state = "invalid"; token = ""; }
      }
      else if (response.status === 404) { state = "invalid"; token = ""; }
      else state = response.status === 429 ? "limited" : "generic";
    } catch (_) { state = "offline"; }
    finally { delete body.token; delete body.password; delete body.passwordConfirm; clearTimeout(timeout); busy = false; render(); }
  });
  addEventListener("pagehide", () => {
    token = "";
    $("password").value = "";
    $("confirm").value = "";
    if (!["verified", "changed"].includes(state)) state = "invalid";
    render();
  });
  render();
})();
