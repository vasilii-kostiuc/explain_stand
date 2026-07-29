-- Наполнение стенда данными. Объёмы подобраны так, чтобы разница
-- seq scan / index scan была заметна, а генерация не занимала вечность.
--   customers   ~ 200 000
--   products    ~  20 000
--   orders      ~ 2 000 000  (customer_id распределён по степенному закону -- есть "звёздные" клиенты)
--   order_items ~ 4 500 000  (у каждого заказа 1-4 позиции)

set client_min_messages = warning;

-- ---------- customers ----------
insert into customers (full_name, email, city, signup_date, is_active, tags)
select
    'Customer ' || i,
    -- часть email в разном регистре -- пригодится для expression index на lower(email)
    case when random() < 0.3
         then upper('user' || i || '@example.com')
         else 'user' || i || '@example.com'
    end,
    -- сильно перекошенное распределение городов: 5 "больших" городов держат основную массу
    (array['Moscow','Saint Petersburg','Kazan','Novosibirsk','Yekaterinburg',
           'Samara','Omsk','Rostov','Ufa','Krasnoyarsk'])[
        least(10, 1 + floor(-ln(random()) * 2))::int
    ],
    date '2020-01-01' + (random() * 2000)::int,
    random() < 0.95,
    case when random() < 0.1 then '["vip"]'::jsonb
         when random() < 0.3 then '["newsletter"]'::jsonb
         else '[]'::jsonb
    end
from generate_series(1, 200000) as i;

-- ---------- products ----------
insert into products (name, category, price, description, attributes)
select
    'Product ' || i,
    (array['electronics','books','clothing','home','toys','sports','beauty','grocery'])[1 + floor(random()*8)::int],
    round((random()*990 + 10)::numeric, 2),
    'Description for product ' || i || ' ' ||
        (array['durable','lightweight','premium quality','budget friendly','best seller',
               'eco friendly','limited edition','new arrival'])[1 + floor(random()*8)::int],
    jsonb_build_object(
        'color', (array['red','blue','green','black','white'])[1 + floor(random()*5)::int],
        'brand', (array['Acme','Globex','Initech','Umbrella','Stark'])[1 + floor(random()*5)::int]
    )
from generate_series(1, 20000) as i;

-- ---------- orders ----------
-- customer_id смещён к маленьким id (степенной закон) -- у части клиентов заказов много, у большинства мало.
-- order_date коррелирует с id заказа (физический порядок вставки = порядок дат) -- удобно для BRIN.
insert into orders (customer_id, order_date, status, total)
select
    (least(200000, 1 + floor(200000 * random() ^ 2)))::bigint,
    timestamp '2022-01-01' + (i::float / 2000000 * (365*3)) * interval '1 day'
             + (random() * interval '1 day'),
    case
        when random() < 0.90 then 'completed'
        when random() < 0.94 then 'shipped'
        when random() < 0.98 then 'cancelled'
        else 'refunded'
    end,
    round((random()*490 + 10)::numeric, 2)
from generate_series(1, 2000000) as i;

-- ---------- order_items ----------
-- 1-4 позиции на заказ, продукт -- равномерно случайный.
insert into order_items (order_id, product_id, quantity, unit_price)
select
    o.id,
    (1 + floor(random()*20000))::bigint,
    (1 + floor(random()*4))::int,
    round((random()*490 + 10)::numeric, 2)
from orders o
cross join lateral generate_series(1, (1 + floor(random()*3))::int) as g;

analyze customers;
analyze products;
analyze orders;
analyze order_items;
