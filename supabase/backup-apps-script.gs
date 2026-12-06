/**
 * ChopPool weekly backup to Google Drive.
 * Paste this into a new project at script.google.com (signed in with the Google account that should keep the backups).
 * Then run "setup" once. It makes the backup key, the "ChopPool backups" folder and the weekly schedule.
 * Every Sunday at about 2 am it saves the whole database as a .json file and keeps the last 8 copies.
 * If a backup fails, or a table could not be read, you get an email.
 *
 * Also (update 65): every night at about 00:30 Accra time it saves the previous day's wallet balances as a .csv
 * in the "ChopPool wallet balances" folder (every customer: opening, added, used, closing, and the total owed).
 * Already set up before? Paste this new version, then run "setup" once more to add the nightly schedule.
 */
var FUNCTION_URL = "https://urdodbvwgujqrlqziain.supabase.co/functions/v1/backup";
var FOLDER_NAME = "ChopPool backups";
var KEEP = 8;
var WALLET_FOLDER = "ChopPool wallet balances";

function setup() {
  var props = PropertiesService.getScriptProperties();
  var key = props.getProperty("BACKUP_KEY");
  if (!key) { key = Utilities.getUuid().replace(/-/g, "") + Utilities.getUuid().replace(/-/g, ""); props.setProperty("BACKUP_KEY", key); }
  folder_();
  ScriptApp.getProjectTriggers().forEach(function (t) { if (t.getHandlerFunction() === "runBackup") ScriptApp.deleteTrigger(t); });
  ScriptApp.newTrigger("runBackup").timeBased().everyWeeks(1).onWeekDay(ScriptApp.WeekDay.SUNDAY).atHour(2).create();
  ScriptApp.getProjectTriggers().forEach(function (t) { if (t.getHandlerFunction() === "runWallets") ScriptApp.deleteTrigger(t); });
  ScriptApp.newTrigger("runWallets").timeBased().everyDays(1).atHour(0).nearMinute(30).inTimezone("Africa/Accra").create();
  Logger.log("Done. Copy this key into Supabase › Edge Functions › Secrets as BACKUP_KEY (skip if it's already there):\n\n" + key + "\n\nThen run runBackup and runWallets once to test.");
}

function runBackup() {
  var key = PropertiesService.getScriptProperties().getProperty("BACKUP_KEY");
  if (!key) throw new Error("Run setup first.");
  var res, body, data;
  try {
    res = UrlFetchApp.fetch(FUNCTION_URL, { method: "post", headers: { "x-backup-key": key }, muteHttpExceptions: true });
    body = res.getContentText();
    if (res.getResponseCode() !== 200) throw new Error("The backup service answered " + res.getResponseCode() + ": " + body.slice(0, 300));
    data = JSON.parse(body);
    if (!data.tables || !data.counts) throw new Error("The backup came back empty.");
  } catch (e) {
    alert_("ChopPool backup failed", "This week's backup was not saved.\n\n" + e.message + "\n\nIf this says 401, the BACKUP_KEY in Supabase doesn't match this script.");
    throw e;
  }
  var day = Utilities.formatDate(new Date(), "Africa/Accra", "yyyy-MM-dd");
  var folder = folder_();
  folder.createFile(Utilities.newBlob(body, "application/json", "choppool-backup-" + day + ".json"));
  // Keep the newest copies only
  var files = [], it = folder.getFiles();
  while (it.hasNext()) { var f = it.next(); if (/^choppool-backup-.*\.json$/.test(f.getName())) files.push(f); }
  files.sort(function (a, b) { return b.getDateCreated() - a.getDateCreated(); });
  files.slice(KEEP).forEach(function (f) { f.setTrashed(true); });
  if (data.problems && data.problems.length) {
    alert_("ChopPool backup saved with gaps", "The backup was saved, but some data could not be read:\n\n" + data.problems.join("\n"));
  }
  var total = Object.keys(data.counts).reduce(function (s, k) { return s + data.counts[k]; }, 0);
  Logger.log("Saved choppool-backup-" + day + ".json: " + Object.keys(data.counts).length + " tables, " + total + " rows, " + data.accounts + " accounts.");
}

// Yesterday's wallet balances (Accra) as a CSV in the "ChopPool wallet balances" folder. Runs every night.
function runWallets() {
  var key = PropertiesService.getScriptProperties().getProperty("BACKUP_KEY");
  if (!key) throw new Error("Run setup first.");
  var day = Utilities.formatDate(new Date(Date.now() - 24 * 3600 * 1000), "Africa/Accra", "yyyy-MM-dd");
  var res, body;
  try {
    res = UrlFetchApp.fetch(FUNCTION_URL, { method: "post", contentType: "application/json", payload: JSON.stringify({ kind: "wallets", day: day }), headers: { "x-backup-key": key }, muteHttpExceptions: true });
    body = res.getContentText();
    if (res.getResponseCode() !== 200) throw new Error("The backup service answered " + res.getResponseCode() + ": " + body.slice(0, 300));
    if (body.indexOf("Closing balance") < 0) throw new Error("The wallet file came back empty.");
  } catch (e) {
    alert_("ChopPool wallet balances not saved", "The wallet balances for " + day + " were not saved.\n\n" + e.message + "\n\nYou can still download them in the app: Admin › Wallets › Download balances.");
    throw e;
  }
  var it = DriveApp.getFoldersByName(WALLET_FOLDER), folder = it.hasNext() ? it.next() : DriveApp.createFolder(WALLET_FOLDER);
  var name = "wallet-balances-" + day + ".csv", old = folder.getFilesByName(name);
  while (old.hasNext()) old.next().setTrashed(true);
  folder.createFile(Utilities.newBlob(body, "text/csv", name));
  Logger.log("Saved " + name);
}

function folder_() {
  var it = DriveApp.getFoldersByName(FOLDER_NAME);
  return it.hasNext() ? it.next() : DriveApp.createFolder(FOLDER_NAME);
}

function alert_(subject, text) {
  MailApp.sendEmail(Session.getEffectiveUser().getEmail(), subject, text);
}
