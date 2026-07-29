-- Схема учебного стенда: интернет-магазин.
-- Намеренно НЕ создаём вторичные индексы (кроме PK) -- их вы будете
-- добавлять сами в ходе упражнений и смотреть, как меняется план.

create extension if not exists pg_stat_statements;
create extension if not exists pg_trgm;

create table customers (
    id           bigint generated always as identity primary key,
    full_name    text        not null,
    email        text        not null,   -- намеренно "грязный" регистр -- для functional index
    city         text        not null,
    signup_date  date        not null,
    is_active    boolean     not null default true,
    tags         jsonb       not null default '[]'::jsonb
);

create table products (
    id           bigint generated always as identity primary key,
    name         text        not null,
    category     text        not null,
    price        numeric(10,2) not null,
    description  text        not null,
    attributes   jsonb       not null default '{}'::jsonb
);

create table orders (
    id           bigint generated always as identity primary key,
    customer_id  bigint      not null references customers(id),
    order_date   timestamp   not null,
    status       text        not null,   -- сильно перекошенное распределение
    total        numeric(12,2) not null
);

create table order_items (
    id           bigint generated always as identity primary key,
    order_id     bigint      not null references orders(id),
    product_id   bigint      not null references products(id),
    quantity     integer     not null,
    unit_price   numeric(10,2) not null
);
