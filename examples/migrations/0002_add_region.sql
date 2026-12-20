-- Each city's administrative region. The column has a default, so the rows
-- already there get one and the check has nothing to say.

-- migrate: up
alter table cities add column region varchar(60) not null default 'Montreal';

update cities set region = 'Capitale-Nationale' where name = 'Quebec';
update cities set region = 'Laval' where name = 'Laval';
update cities set region = 'Outaouais' where name = 'Gatineau';
update cities set region = 'Monteregie' where name = 'Longueuil';
update cities set region = 'Estrie' where name = 'Sherbrooke';

-- migrate: down
alter table cities drop column region;
