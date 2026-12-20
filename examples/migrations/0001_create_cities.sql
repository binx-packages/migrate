-- Quebec's biggest cities.

-- migrate: up
create table cities (
  name varchar(100) primary key,
  population int not null
);

insert into cities (name, population) values
  ('Montreal', 1762949),
  ('Quebec', 549459),
  ('Laval', 438366),
  ('Gatineau', 291041),
  ('Longueuil', 254483),
  ('Sherbrooke', 172950);

-- migrate: down
drop table cities;
