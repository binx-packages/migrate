-- Trips between two cities, by road.

-- migrate: up
create table trips (
  id int primary key,
  from_city varchar(100) not null references cities (name),
  to_city varchar(100) not null references cities (name),
  km int not null
);

insert into trips (id, from_city, to_city, km) values
  (1, 'Montreal', 'Quebec', 253),
  (2, 'Montreal', 'Sherbrooke', 147),
  (3, 'Gatineau', 'Montreal', 206);

-- migrate: down
drop table trips;
