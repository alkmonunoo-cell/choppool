# ChopPool changes

Each release can be undone with `git revert <commit>` (app) plus the database note below.

## 1 Jan 2027 · File links open the file, not the app
- sw.js: opening a link to a file on choppool.com (e.g. the email signature image at /brand/email-signature.png, or a PDF) now shows that file instead of the app's login screen, and such a file can no longer replace the saved app page. Opening the app itself is unchanged (still instant from the saved copy).

## 31 Dec 2026 · Building areas ("InvestCorp · Dzorwulu") (update 72)
- Each building has an **Area**, shown after its name wherever a building is named: the header (a long name shortens so the area always shows), building picker and chips, pools, orders, shares, discounts, the vendor and rider pages, the drop-point page, team screens and every vendor/rider WhatsApp message. No area: just the name; a name that already says the area isn't repeated.
- Adding a building: a new Area box fills itself from the pin (OpenStreetMap), and can be changed. The "Already on ChopPool?" and "Same building?" prompts show the area.
- A building with the same name more than 1 km away is now a different building (one company, two offices); nearby it's still the same one.
- Team Buildings: Area on each building card, and "Fill in from the map" fills every missing area from its pin (then check and change any).
- Database: sites.area, site_label(), public_sites, kitchen_view, rider_view, host_view, request_site (p_area). Functions: sms, notify. Tests: tests/db/t72.sql (t68 R3 updated), tests/e2e/a72.js.

## 31 Dec 2026 · Income statement: revenue after cashback and customer credits
- Revenue now shows delivery **after** cashback (Delivery charged, less delivery cashback) and customer credits net of what vendors paid back, both as reductions of revenue (IFRS 15: money returned to customers is not a cost). Direct costs are now trips and Paystack fees only. Profit is unchanged; margins are now on the real revenue (Dec 2026: revenue GHS 86, gross margin 33%, instead of GHS 223 and 13%).
- A note under the title explains the basis (agent for food; only the commission counts). Test: tests/e2e/i71.js (checks the old and new statements give the same profit).

## 31 Dec 2026 · Extra plates counted as received (update 71)
- Fixed: a second meal added to the same pack (an extra plate on the same code) was only marked collected when the customer tapped Got my food, or when it confirmed itself, never received. So the team card said "All 3 meals received" for a 4-meal pool, and what's owed to the vendor left that plate out. Now one Got my food receives every meal in the pack, and the automatic confirm does the same.
- One-time fix: past extra plates are marked received where their main order was; the update's result line says how many. Cashback is unchanged (it was already worked out on the whole order).
- Team pool card counts every meal ("All 4 meals received").
- choppool-update.sql's result line also lists any vendors whose WhatsApp number is used by another vendor.
- Database: confirm_received, housekeeping. Tests: tests/db/t71.sql, tests/e2e/x71.js.

## 31 Dec 2026 · One WhatsApp message for a single building
- sms function: a vendor with one building gets one message for "See my orders" (title, packs, cooking totals, money and the next button), instead of the building message plus a summary. Two or more buildings: one per building, then the summary, as before. After Confirm batch with one building, the reply carries the Packed ✓ button. Test: tests/e2e/walist.js.
- choppool-update.sql (version 70): the vendor-number clean-up no longer uses a scratch table, so Supabase stops warning about Row Level Security when it runs.

## 31 Dec 2026 · Ordered here today, one number per vendor, payment number for the team (update 70)
- Home: **"Ordered here today"** under Active pools lists the building's closed pools for the day (after cut-off, including pools the vendor hasn't confirmed yet): vendor, meals, top dishes ("Banku and Okro × 3"), status (Orders closed / Packing / Ready for pickup / On the way / Delivered) and delivery each. Tapping opens the vendor to order for the next day. Nothing personal (no names, phones or codes); test pools hidden from customers. Hidden when nothing closed.
- Empty state after cut-off: "No pools for tomorrow yet. Start one… N pools closed here today." (was "No active pools … yet today").
- One number per vendor: her main number (alerts, sign-in) always follows her WhatsApp number. A number another vendor already has is refused with a clear message (the team sees which vendor) instead of silently keeping the old number, which sent alerts to both. The update matches existing vendors and lists any it couldn't (number used by another vendor) in its result.
- Team vendor card: "MoMo payout number" and network can be edited (not on the vendor's own page).
- Database: site_day_pools(site, date); kitchens_phone_sync refuses clashes; one-time number clean-up. Tests: tests/db/t70.sql, tests/e2e/d70.js, tests/e2e/p70.js.

## 31 Dec 2026 · Clearer vendor dish counts, agreement and tour on new phones
- WhatsApp: dish counts read "Banku and Okro × 3" (was "3 Banku and Okro"), in the orders-closed message, the new-pool alerts and the full list. Totals read "Jollof × 4 (GHS 40 each) = GHS 160"; extras "(+ Egg × 3)". Functions: sms, notify. Test: tests/e2e/walist.js.
- sms function: every failed WhatsApp send is logged (function logs and msg_log kind `wa_failed`, with Meta's error code), and each vendor tap or reply is logged with the vendor's name, so a missing reply can be traced.
- Vendor and rider pages: the tester agreement now shows on its own; the quick tour ("How this page works") only comes after it. On a new phone, a vendor or rider who already agreed goes straight to her page, with no agreement or tour (Help › See the quick tour again still works). Test: tests/e2e/v71.js.

## 31 Dec 2026 · Quieter pool card hints
- The yellow hint lines on pool cards are now grey with a small amber icon (an "invite" icon for a pool with only you, a clock for fully booked or waiting for the vendor). Prices stay green and no longer split across lines.
- New wording when you're the only one in your pool: "Invite others · delivery drops to GHS X a meal" (was "…share it so delivery drops to…"). Today's strip says "You're the only one so far · invite others".
- In a pool you've joined, **Invite** (with the share icon) is now the main button, and adding another meal is a small round + beside it. The line reads "Invite others · delivery drops to GHS X a meal" (was "Add and delivery drops to…"). Pools you haven't joined keep Join / Start pool; full pools show no Invite.
- No database or function change. Test: tests/e2e/h70.js (light and dark).

## 30 Dec 2026 · Menu sections, test vendor tag (update 69)
- Menu sections ("Starters", "Rice meals", "Soups"): each dish has an optional Section field. Sections already on the menu are offered as you type, and "+ Add dish" starts with the last dish's section. Vendors who skip it keep a plain menu, as before.
- Menu photos pick up the menu's headings: the check list shows dishes under them, and they arrive in the editor with their section (vendor page, setup form, team editor and the invite setup).
- Customers see dishes under their section headings in the vendor's order ("Most ordered" stays on top). With 3 or more sections, a row of chips under Menu jumps to each one.
- Test vendors are tagged "Test · team only" next to their name on vendor cards, lists and the vendor page (like the test building).
- Database: menu_items.section; vendor_set_menu, vendor_setup_save, vendor_setup_get, kitchen_view and vendor_branch_new carry it. Older apps that don't send a section leave it as it is. Function: menuscan. Tests: tests/db/t69.sql, tests/e2e/m69.js.

## 30 Dec 2026 · Upload your menu on the team's vendor form
- Fixed: on the vendor form the team sends (the "Fill in the form" link, #vendor-setup-…), "Upload your menu" asked to sign in. It now uses the vendor's own link, like the invite setup. No database or function change. Test: tests/e2e/b68b.js.

## 30 Dec 2026 · Vendor link: automatic sending on hold
- "Send link" on a vendor opens your own WhatsApp with the message ready again (as before update 68). Sending from the ChopPool number costs per message, so it's on hold; the sms function keeps the vendor_link action unused, and the vendor_page_link template isn't needed yet. No database change.

## 30 Dec 2026 · Adding buildings, vendor link on WhatsApp, menu photos (update 68)
- Adding a building (customers): the button reads "Add building" and waits for a map pin, a name and a drop point, saying what's still missing. The wording says it goes live straight away (no approval, as before); success says "Building added".
- Similar names already on ChopPool are suggested while typing ("Already on ChopPool? … Use this"), using the part before any comma, ignoring shared words (tower, hostel, house…) and allowing small typos.
- A building within 80 m: the app asks "X is 40 m away. Is it the same building? [Yes, use it] [No, it's different]" instead of quietly using it. "No, it's different" adds the new one (a building with the very same name is still used instead). Database: request_site(p_force_new).
- Team: Add building and Add vendor need a map pin.
- Vendor page link: "Send link" sends it from the ChopPool number (WhatsApp template vendor_page_link, SMS if WhatsApp can't) and says "Link sent to 024 …". If it can't go, it opens your WhatsApp with the message ready, as before.
- Menu photos: on a computer, drop a photo on "Upload your menu" ("Or drag a photo here"). Fixed: during setup from the invite link, Upload your menu asked to sign in; it now uses her link.
- Functions: sms (vendor_link). Tests: tests/db/t68.sql, tests/e2e/b68.js.

## 30 Dec 2026 · Show password eye removed
- Reverted the eye button added earlier today: phones already show their own show-password eye, so two appeared and clashed. Back to update 67 exactly. No database change.

## 30 Dec 2026 · Test vendor, "Near you" distance, ChopPoolers threshold (update 67)
- "Near you" in the building picker lists only ChopPool buildings within a set distance (default 400 m; before, the 5 closest at any distance). "Already on ChopPool nearby" when adding a building uses the same distance (was 600 m). None in range: "No ChopPool buildings within 400 m. Search for yours or pin it on the map."
- "N ChopPoolers here" shows from a set number of different paying customers in the last 30 days (default 5, as before).
- Both in Admin › Vendors & menus › Settings › "Buildings near you and ChopPoolers" (50–5000 m, 1–100 people).
- Test vendor: "Test vendor (team only)" on a vendor and "Test building (team only)" on a building. Only team accounts see them; a test building lists only test vendors and the other way round; customers and guests can't order there. Test orders skip payment (marked paid by the team), never write wallet entries (no wallet payment, refund or cashback), and are left out of the dashboard, today's lists, problems, money report, P&L, weekly report, vendor and rider dues, shortage reports, account counts, the year recap and the public board and activity. Riders get no alerts for test pools. The vendor side works as normal (page, WhatsApp, Confirm batch, Packed, Out of something).
- Admin › Vendors & menus › Settings › Test vendor: lists test vendors, buildings and today's test pools (Mark picked up / Mark delivered) and Clear test data. A vendor or building with real orders can't become a test one; testing switches off only after clearing.
- Database: settings.near_m, settings.fam_min; is_test on kitchens, sites, pools, orders (set when made); triggers; test_order_paid, admin_clear_test; public views and board_data hide test rows from customers; report functions leave test data out. Report results on real data checked identical before and after the update, and with test data added.
- Functions: notify (no rider alerts for test pools).
- Tests: tests/db/t67.sql, tests/e2e/t67.js.

## 16 Dec 2026 · Vendors run the day from WhatsApp, or the app (update 66)
- Orders closed: new template `vendor_orders_list` ("Hi {name}, orders are closed for today: {5 meals for 2 buildings}. {per building, dishes and paid extras}. Ready by {time}.") with buttons [See my orders] (quick reply) and [Open my page] (her page). Until Meta approves it, the old `vendor_orders_closed` goes out instead.
- See my orders (or typing OK / ORDERS / LIST): one message per building, in pickup order: numbered packs by code with each price (extras priced separately), notes, swaps, building subtotal and a [Packed ✓] button. Then a summary: what to cook in total (count × price), today's money (food, ChopPool fee, items she didn't have, You receive) and [Confirm batch] [Out of something?]. Long lists split under WhatsApp's limits.
- Confirm batch: every building to "Packing" for customers. Packed ✓: that building to "Food ready", rider told; before Confirm it does both in order; Undo for 10 minutes. Out of something?: pick the item from today's orders, see how many customers it affects, confirm; customers get the usual swap/refund choice and she gets each answer with her new total (while WhatsApp's 24-hour window is open). Opening the list confirms nothing. Same database functions as her page, so app and WhatsApp stay in sync.
- Only registered vendor numbers (and branch owners) are acted on; every message is checked as really from Meta and handled once. Anyone else still gets the auto-reply. Other text from a vendor gets one short pointer (at most every 6 hours).
- Vendor page: after cut-off, one "Confirm batch" for every building ("Orders are closed: N meals for 2 buildings. All set? …"); "You receive today" on the Make card; Your settings › WhatsApp › "Orders on WhatsApp" switch (off = no WhatsApp from ChopPool, app alerts only, with a reminder to turn alerts on). "More may come until …" no longer shows after the cut-off.
- Database: kitchens.wa_orders, wa_inbox (server only), kitchen_wa / kitchen_wa_set, kitchen_unready (10 minutes), kitchen_day_money, wa_kitchens(phone) (server only).
- Functions: sms (the Meta webhook now runs the vendor flow) and notify (new template, her switch, swap/refund updates). Albert: deploy both, set the webhook to the sms function with messages subscribed, add WHATSAPP_VERIFY_TOKEN and WHATSAPP_APP_SECRET, submit the template.
- Tests: tests/db/t66.sql, tests/e2e/walist.js (message layout), tests/e2e/wahook.js (webhook end to end with fakes).

## 6 Dec 2026 · Wallet balances by day, and "Your 2026 with ChopPool" (update 65)
- Admin › Wallets (owner): "Wallet balances for a day" with a date picker and Download balances. CSV: Day, Name, Email, Phone, Opening balance, Added, Used, Closing balance, plus "Total owed to customers". Worked out from wallet history, so any past day is exact.
- Nightly file: the backup function answers {"kind":"wallets","day"} with the same CSV; the Google Apps Script (supabase/backup-apps-script.gs) saves yesterday's file at ~00:30 Accra in Drive › "ChopPool wallet balances" and emails if it fails. Albert: paste the new script, run setup once.
- Home: "Your 2026 with ChopPool" card (signed-in customers who ordered that year), 20 Dec to 10 Jan, below the pools (not a banner): saved on delivery, meals, pools joined, favourite vendor and go-to dish, Share button. Closes for good with the X. Loaded when the phone is idle and cached, so Home is no slower.
- Database: wallet_balances_on(day) (service key only), admin_wallet_balances(day) (owner), my_year(year) (signed-in).

## 4 Dec 2026 · Vendor terms v2: ChopPool as collection agent (update 64)
- Vendor terms now include "How the money works": ChopPool collects customer payments on the vendor's behalf as her collection agent; the food money is hers; ChopPool takes off its fee and the cost of items she didn't have (refunded to the customer) and pays the rest; ChopPool doesn't buy or resell food; the vendor is the seller of the food and responsible for it. (For VAT: ChopPool's turnover is its own fees, not the food.)
- Every vendor on an older version sees "Updated ChopPool terms" on her page and taps Accept once. Her cooking isn't paused for this (only fee changes pause automatic days).
- When ChopPool takes no fee, the terms say so instead of listing "GHS 0.00" examples.
- Database: kitchens.terms_v, kitchen_terms_v(token); kitchen_accept_terms records version 2.

## 2 Dec 2026 · New sign-ups per week (update 63)
- Admin › Team › Customer accounts (owner): bar chart of new sign-ups per week for the last 12 weeks (Monday weeks, Accra time), "N this week · N last week · N in 4 weeks", tap a bar for that week's sign-ups and how many account holders ordered, and a table view.
- Database: admin_signups_weekly(weeks) (owner only; team emails not counted).
- Loads only on that page, so the dashboard is no slower.

## 2 Dec 2026 · Team sign-in: full width on phones
- The team sign-in card shrank to its content on phones after the width change. It now fills the phone width (max 460px, centred, on larger screens).

## 2 Dec 2026 · Team screens: a resumed tab signs out on the first tap
- Phones resume a sleeping browser tab without reloading it, and the first tap used to count as fresh activity before the timer looked, so the team screens stayed usable. Now: on resume (visible, page show, focus) and on any tap, if the quiet time or 12 hours is up, you're signed out and that tap does nothing (no change goes through).
- Tabs opened before this update still run the old version until they're reloaded once.
- Test: tests/e2e/idle.js (needs a copy where the demo skips are removed; see the file).

## 2 Dec 2026 · Team screens: no width jump, sign-out checked straight away
- The wide team layout is set before the first frame (no narrow-then-wide jump when opening #admin in a browser). Sign-in and single notes stay narrow and centred.
- Safety sign-out (Settings › Team screens, default 15 quiet minutes; 12 hours max): the last activity is now kept on the phone, so when a browser tab is reopened after the limit you go straight to sign-in, instead of seeing the team screens for a few seconds and then being signed out. Signing in or out resets it. Customer side is not affected.
- No database change.

## 2 Dec 2026 · Savings by month (update 62)
- Wallet card: "You've saved GHS x this month as a ChopPooler"; when nothing yet this month, "You saved GHS x last month as a ChopPooler"; no line if both are 0.
- One toast on the first open of a new month: "You saved GHS x last month as a ChopPooler 🎉". Replaces the lifetime milestone toasts. The first look after this update only records the month (no toast).
- Database: fam_stats also returns month, last_month, month_key (Accra time); index wallet_entries(user_id, created_at).
- Next: year-end "Your 2026 with ChopPool" card, before 20 Dec.

## 1 Dec 2026 · ChopFam tidy-up
- Home header now reads "{n} ChopPoolers here" (one term), above the building name, from 5 people.
- No more savings card at the top of Home. The wallet card in Account shows "You've saved GHS x as a ChopPooler", and a small toast appears only when a new milestone (GHS 20, 50, 100, 200, 500, 1000) is passed. Savings from before this update never trigger it.
- No database change.

## 1 Dec 2026 · ChopPoolers and the ChopFam (update 61)
- Sign-up: "Excited to have you as part of the ChopFam, {first name} 👋". Sign-up email heading stays "Welcome to ChopPool".
- Home header: "ChopFam · {n} ChopPoolers" above the building name once 5+ people ordered there in the last 30 days (else "Delivering to").
- Pool alerts: as a pool grows (3, 5, 8, 12, 16, 20 people), those already in it get "2 ChopPoolers just joined your {vendor} pool". Not sent when "1 seat left" applies; newcomers aren't told about themselves. Can be muted ("More ChopPoolers join your pool").
- Savings milestone: a one-time card on Home at GHS 20, 50, 100, 200, 500, 1000 of delivery cashback: "You've saved GHS x as a ChopPooler".
- Never used in payments, refunds, errors or support wording.
- Speed: one small call (fam_stats), run when the phone is idle and cached for 30 minutes per building; nothing waits for it, no layout shift.
- Database: fam_stats(site), index orders(site_id, order_date). notify function: joined alert.
- Undo: revert the commit; the function can stay.

## 1 Dec 2026 · Vendor WhatsApp: heads-up when she's already cooking
- A vendor who is already cooking that day (always on, or confirmed for the date) now gets the new template `vendor_pool_open`: "a new pool opened, nothing to confirm, orders close at …". Vendors who still need to confirm keep `vendor_new_pool` (its 4th value is now just the confirm-by time).
- notify function only. Needs the vendor_pool_open template approved in Meta.

## 1 Dec 2026 · "Upload your menu" for new vendors
- The menu photo button is now called "Upload your menu" (photo from the camera or the gallery).
- Invited vendors' setup link (step 2, Your menu) has it too: the dishes, prices and extras fill in the list, then she checks the prices and taps Next. Extras now show under each dish there.
- No database change.

## 1 Dec 2026 · Menu photo key reminder (update 60)
- Admin › Settings › Menu photos: "This key expires on" date and a "Check the key" button (free check, lists models only).
- Dashboard (owner): a "Needs you now" note 3 days before the key expires, when it has expired, or as soon as a menu photo fails because the key is wrong/expired or the API account is out of credit. "Fix" opens Settings.
- menuscan function: records why a try failed (key / credit / other), and the team sees a clear message; vendors see "type the dishes for now".
- Database: menu_scans.kind and .err, settings.menu_key_until, admin_menu_key().
- Undo: revert the commit; the columns can stay.

## 1 Dec 2026 · Snap your menu (update 59)
- Menu editor (vendor page, vendor setup link, Admin › vendor, Admin › new vendor): "Snap your menu" button. A photo of the menu board or price list is read by AI (new `menuscan` server function), and the dishes, prices and extras appear as a checklist. Unclear prices are marked "Check this price"; dishes already on the menu start unticked.
- Ticked dishes go into the editor (highlighted), and are saved with the normal Save menu, so new paid dishes still wait for the owner's approval. Nothing is saved by the scan itself.
- Limits: 12 scans a day per vendor, 60 per team member. Photos are shrunk on the phone first (max 1600px) and are not stored.
- Database: table menu_scans (who scanned, when, how many dishes; team can read).
- Needs the ANTHROPIC_API_KEY secret in Supabase and the menuscan function deployed with Verify JWT off. Without the key the button explains that menu photos aren't switched on yet.
- Undo: revert the commit and delete the menuscan function; the table can stay.

## 1 Dec 2026 · Owed to each vendor on the dashboard (update 58)
- Dashboard (owner): "Owed to vendors" now lists each vendor for the day: food, ChopPool fee, what she didn't have, and what she's owed. The total adds up the vendors.
- Money owed: each seller's amount due now takes off items she didn't have (update 57), and the line shows "didn't have −GHS x".
- Database: admin_dues returns `short` and subtracts deductions from `due`.
- Undo: revert the commit; re-run update 57's admin_dues from schema history if needed.

## 1 Dec 2026 · Sold out today, and items a vendor didn't have (update 57)
- Vendor page: "Sold out" card while cooking. Tap a dish or a paid extra to mark it sold out for the day (undo any time). Customers can't order it; on menus it shows "Sold out today", sold-out extras are hidden.
- If paid orders already have it (any time, including after cut-off from "Out of something? Tell customers" on the packing list), the vendor confirms and each customer gets a push alert, a bell notice and a banner on the order card: swap for an extra/dish at the same price or less (difference refunded), or money back. A whole dish with no swap cancels that meal with a full refund. No answer in 15 minutes = money back automatically.
- Packing list shows each answer: waiting (minutes left), "Pack X instead of Y", "Don't pack X (refunded)". The Make card counts what she actually makes.
- Refunds go to the wallet (account holders) or Refunds due (guests). What a customer didn't get comes off the vendor's earnings, not ChopPool's profit.
- Team: Refunds & problems → "Vendor didn't have it" (order code, item, amount; wallet now [owner], mobile money, or "was already credited"). "Already credited" puts that amount back into profit.
- Money report: new columns "Vendor didn't have" (off Owed to vendors and the vendor's Earned) and "Recovered from vendors" (added to profit); the income statement shows "Recovered from vendors" under direct costs.
- Database: tables sold_out, order_shortages; functions kitchen_sold_out, kitchen_out_of, kitchen_shortages, my_shortages, shortage_answer, shortage_expire, admin_shortage, admin_money_shortages; a trigger refuses sold-out orders. notify function: shortage push + auto money back on each tick.
- Undo: revert the commit; the tables can stay (nothing else reads them). To stop blocking orders: `drop trigger orders_sold_out_check on orders;`

## 1 Dec 2026 · Past orders by date, tap for details (app only)
- Past orders are grouped by day ("Today · Tue 1 Dec", "Yesterday · …", then the date). Each row: vendor, dishes, amount (or Cancelled/Refunded), stars if rated; today's cancellations also say why.
- Tap a past order: the bill (or what happened if cancelled), Rate this lunch / your rating, Order again, Keep my cashback (guests), Report a problem (same day only).
- Undo: revert the commit.

## 1 Dec 2026 · Cleaner order cards (app only, no database change)
- Card shows vendor, dishes, code, progress bar, one status line and only the action needed now (Got my food / Pay / Fix payment, Share while the pool is open, Keep my cashback for guests). "You can change this until …" while changes are allowed, and "Details ›".
- Tap the card (or Details) for the bill: dishes, food, delivery (full trip), service fee, payment fee, total, wallet used, how it was paid, shared delivery and cashback, meals, delivery time, drop point; Add a plate, Share, Report a problem, Cancel order.
- Calmer colours: no orange outline, no step labels, neutral "Got everything?" panel, grey delivery text. Undo: revert the commit.

## Update 56 · 1 Dec 2026 · WhatsApp alerts for vendors
- Vendors get WhatsApp (or SMS when it's on) alerts: new pool (confirm by … / or "orders close at …" when she's already cooking), one reminder before her confirm deadline, and "orders closed" with the count by dish and the ready time. Sent to her number and the branch phone. Each once per pool/day.
- Vendors already cooking (confirmed for the day) now also get the "New pool" phone alert.
- Link in the alerts: choppool.com/?k=… opens her vendor page.
- Team: "WhatsApp alerts: on/off" per vendor on the Vendors list. Message log shows "Vendor alert".
- Needs 3 WhatsApp templates: vendor_new_pool, vendor_reminder, vendor_orders_closed. Undo: revert the commit (column wa_alerts can stay).

## Update 55 · 26 Nov 2026 · Vendor branches
- One vendor, several branches: the owner's phone number and PIN sign in to all of them. Each branch has its own location, menu, days, capacity and an optional phone for riders.
- Customer invites her number far (over 300 m) from all her branches: "Another branch of …?" Yes asks the owner to confirm ("Is this your branch?" with the pinned spot); No sends the customer back to check the number. Within 300 m: joins that branch.
- New branches copy her menu, days and payout. She can also add a branch herself from her vendor page (branch switcher at the top).
- Team: "Link as branch of…" on Vendors and New vendors; "Owner says this isn't her branch" shows in New vendors.
- sms function: branch checks go to the owner's number (WhatsApp template `branch_check`, else SMS, else the team).
- Undo: revert the commit; the parent_id column can stay.

## Update 54 · 25 Nov 2026 · Invite a vendor, vendor PIN sign-in, WhatsApp messages
- Customers **invite** a vendor in 3 steps (name + phone, search/map pin, optional dish names). ChopPool sends her the link by WhatsApp or SMS; the customer never sees it. Signed-in customers only, 3 new vendors a day each (Settings).
- Duplicates: same phone (any format) joins the existing vendor; a similar name within 300 m asks "Is this her?"; "different vendor" is flagged for the team to merge. One vendor per phone number in the database.
- "Waiting for…" cards on the Vendors tab. **Remind** goes to the team only, once a day.
- Vendor: opens the link → 3 steps (confirm, menu with quick dishes and prices, days + MoMo + 4-digit PIN, "also serve other buildings"). "Let ChopPool set it up for me" option. Stays signed in; phone + PIN on a new phone; Forgot PIN by code. "Not interested" pauses invites for 30 days.
- Team: New vendors shows invite status, waiting customers, reminders, possible duplicates (Merge), "Send setup link", "Fill in for her", approve for every building, and vendors asked for at other buildings. Waiting customers get a bell alert when she's live.
- Messages: sms function now sends sign-in codes, invites and vendor codes by WhatsApp or SMS (order set in Admin › Settings › Messages), logs them, retries a failed WhatsApp invite by SMS, auto-replies to messages on the alerts number.
- Old "Add a vendor" (which gave the customer the vendor's link) is closed.
- Undo database: leave it (the new tables and columns are unused by the old app); the old app's add_vendor would need update 41's version restored.
