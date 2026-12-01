-- ChopPool update 56: vendors get WhatsApp (or SMS) alerts for a new pool, a reminder to confirm, and when orders close.
-- The team can switch them off per vendor. Safe to run more than once.
alter table kitchens add column if not exists wa_alerts boolean not null default true;

select 'ChopPool database is up to date (version 56)' as result;
