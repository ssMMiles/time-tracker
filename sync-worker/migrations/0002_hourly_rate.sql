-- Optional pay per hour for a project, in an ISO 4217 currency.
ALTER TABLE projects ADD COLUMN hourly_rate REAL;
ALTER TABLE projects ADD COLUMN currency_code TEXT;
