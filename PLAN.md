# Стенд для практики EXPLAIN в PostgreSQL

## Подключение

```
docker compose up -d          # поднять/пересоздать контейнер
docker exec -it explain_stand psql -U stand -d stand
```

Порт наружу: `localhost:5433` (юзер/пароль/база: `stand`/`stand`/`stand`),
чтобы не конфликтовать с локальным postgres, если он есть.

Полный сброс стенда (пересоздать данные с нуля):
```
docker compose down -v && docker compose up -d
```

## Схема

- `customers` (200k) — `city` сильно перекошен (5-10 городов держат основную массу),
  `email` в разном регистре, `tags` jsonb.
- `products` (20k) — `category`, `attributes` jsonb, `description` text.
- `orders` (2M) — `customer_id` распределён по степенному закону (мало клиентов
  с кучей заказов), `order_date` коррелирует с физическим порядком строк,
  `status` перекошен (90% completed).
- `order_items` (6M) — `order_id`, `product_id` без индексов.

**Индексов на внешних ключах и фильтруемых колонках сознательно нет** —
кроме PK. Это стартовая точка для всех упражнений.

Полезные настройки уже включены: `track_io_timing=on` (для BUFFERS с таймингами),
`work_mem=4MB`, `shared_buffers=256MB` — маленькие специально, чтобы легче
было спровоцировать spill/сортировку на диск и увидеть эффект их увеличения.

Всегда используйте `EXPLAIN (ANALYZE, BUFFERS)`, а не просто `EXPLAIN` —
иначе вы видите только оценки планировщика, а не что произошло на самом деле.

---

## Блок 1. Базовые понятия: seq scan vs index scan

1. `select * from orders where customer_id = 12345;` — посмотрите на Seq Scan
   (см. пример выше). Отметьте `rows` (estimate) vs `actual rows`, Buffers.
2. Создайте `create index on orders(customer_id);` и повторите запрос.
   Сравните cost, время, buffers hit/read.
3. Найдите клиента с очень большим числом заказов
   (`select customer_id, count(*) from orders group by 1 order by 2 desc limit 5;`)
   и выполните тот же запрос для него. Индекс всё ещё используется? Почему план
   может вернуться к Seq Scan при высокой selectivity — посмотрите на
   `random_page_cost` и долю строк.
4. Подкрутите `set enable_seqscan = off;` в сессии и сравните "принудительный"
   план с естественным — так виден настоящий cost seq scan.

## Блок 2. Оценки строк и статистика

1. `explain select * from customers where city = 'Moscow';` vs
   `... where city = 'Krasnoyarsk';` — разная selectivity, разные планы после
   добавления индекса на `city`.
2. Посмотрите на реальную гистограмму: `select city, count(*) from customers
   group by city order by 2 desc;`
3. `select * from pg_stats where tablename='customers' and attname='city';`
   — сравните `n_distinct`, `most_common_vals`, `most_common_freqs` с
   реальностью.
4. Занизьте статистику и посмотрите, как ломаются оценки:
   `alter table customers alter column city set statistics 10;`
   `analyze customers;` — сравните estimate/actual rows с default (100).
   Верните обратно (`set statistics 100`).

## Блок 3. Составные и покрывающие индексы

1. Запрос с двумя условиями:
   `select * from orders where customer_id = 12345 and status = 'completed';`
   Создайте сначала `(customer_id)`, затем `(customer_id, status)` —
   сравните планы.
2. Поменяйте порядок колонок в индексе местами
   `(status, customer_id)` — почему для этого запроса он хуже (или лучше)?
   Подумайте в терминах selectivity первой колонки.
3. Index-Only Scan: `select customer_id, status from orders where
   customer_id = 12345;` с индексом `(customer_id, status)` — должен
   появиться `Index Only Scan` без обращения к heap (смотрите `Heap Fetches`).
4. То же самое, но добавьте в SELECT колонку, которой нет в индексе
   (например `total`) — Index Only Scan пропадёт. Почините через
   `create index ... (customer_id) include (status, total);`

## Блок 4. JOIN-стратегии

1. `select c.full_name, o.id, o.total from customers c join orders o
   on o.customer_id = c.id where c.city = 'Kazan';`
   — без индексов должен быть Hash Join. Посмотрите на build/probe side.
2. Добавьте индекс на `orders(customer_id)` — Nested Loop может стать
   выгоднее для маленького числа клиентов из Казани.
3. Принудительно сравните: `set enable_nestloop = off;` /
   `set enable_hashjoin = off;` / `set enable_mergejoin = off;` по очереди
   и смотрите, как меняется cost и время при одном и том же результате.
4. Merge Join: отсортируйте вручную —
   `select * from orders o join order_items oi on oi.order_id = o.id
   where o.id between 1000 and 2000;` с индексами на PK по обеим сторонам —
   ищите Merge Join vs Nested Loop с Index Scan.
5. Три таблицы: customers -> orders -> order_items -> products, посмотрите
   на порядок джойнов, который выбрал планировщик, и почему (`join_collapse_limit`,
   `from_collapse_limit`).

## Блок 5. Агрегация и сортировка

1. `select customer_id, count(*), sum(total) from orders group by customer_id
   order by 2 desc limit 20;` — без индекса: Seq Scan + HashAggregate + Sort/Top-N.
2. `explain (analyze, buffers) select ... order by total desc limit 20;`
   на всей таблице orders — посмотрите, использует ли планировщик
   "Top-N heapsort" вместо полной сортировки (ищите `Sort Method: top-N heapsort`
   в EXPLAIN ANALYZE, не просто EXPLAIN).
3. Уменьшите `work_mem` до 64kB на сессию (`set work_mem='64kB'`) и повторите
   тяжёлый `group by`/`order by` без индекса — ищите `Sort Method: external merge`
   (спилл на диск) в actual-выводе. Верните `work_mem` к 4MB/выше и сравните.
4. `create index on orders(customer_id, total);` — помогает ли GroupAggregate
   вместо HashAggregate избежать сортировки?

## Блок 6. Частичные и функциональные индексы

1. `select * from orders where status = 'refunded';` — очень низкая
   selectivity (около 1-2%). Обычный индекс на status почти бесполезен
   из-за высокой доли 'completed'. Сделайте:
   `create index on orders(status) where status in ('refunded','cancelled');`
   и сравните с полным индексом на status.
2. Функциональный индекс: `select * from customers where lower(email) =
   'user555@example.com';` — сначала без индекса, потом
   `create index on customers(lower(email));`.

## Блок 7. GIN/GiST и полнотекстовый поиск

1. `select * from products where attributes @> '{"color":"red"}';`
   без индекса, затем `create index on products using gin(attributes);`.
2. Полнотекстовый поиск:
   `select * from products where to_tsvector('english', description)
   @@ to_tsquery('english', 'durable');`
   → `create index on products using gin(to_tsvector('english', description));`
3. Триграммы (расширение `pg_trgm` уже установлено) для ILIKE/LIKE '%...%':
   `select * from customers where full_name ilike '%omer 555%';` без индекса,
   затем `create index on customers using gin(full_name gin_trgm_ops);`.

## Блок 8. BRIN vs B-tree на больших "отсортированных" данных

`order_date` физически коррелирует с порядком вставки в `orders`.
1. `select * from orders where order_date between '2023-06-01' and
   '2023-06-07';` без индекса.
2. Создайте B-tree: `create index on orders(order_date);` — заметьте размер
   индекса (`\di+`) и план.
3. Удалите его, создайте BRIN: `create index on orders using
   brin(order_date);` — сравните размер индекса и план/скорость. Обсудите,
   почему BRIN работает здесь хорошо (корреляция), и когда он был бы бесполезен.
4. Проверьте корреляцию: `select attname, correlation from pg_stats where
   tablename='orders' and attname='order_date';`

## Блок 9. Подзапросы, EXISTS, IN, CTE

1. Сравните три эквивалентных запроса "клиенты, у которых есть заказы
   на сумму > 400": через `IN (subquery)`, через `EXISTS`, через `JOIN +
   DISTINCT`. Планы совпадают? Где планировщик "разворачивает" (unnest)
   подзапрос, а где нет.
2. CTE: `with big_orders as (select * from orders where total > 400)
   select * from big_orders where customer_id = 12345;` — сравните план
   в PG 16 (CTE по умолчанию инлайнится) с принудительным
   `... as materialized (...)`. Найдите разницу в Buffers/времени.

## Блок 10. Пагинация и LIMIT/OFFSET

1. `select * from orders order by id limit 20 offset 0;` — дёшево.
2. `select * from orders order by id limit 20 offset 1000000;` — тот же
   план по форме, но заметно дороже: почему (сколько строк реально
   пролистывается)? Как это чинит keyset-пагинация
   (`where id > :last_id order by id limit 20`)?

## Блок 11. Параллелизм

1. Тяжёлый агрегат по всей таблице `orders` (`select status, avg(total)
   from orders group by status;`) — найдите `Gather`/`Parallel Seq Scan`
   в плане, посмотрите `Workers Planned` vs `Workers Launched`.
2. `set max_parallel_workers_per_gather = 0;` — сравните план/время без
   параллелизма. Верните обратно.
3. Подумайте, почему для точечного запроса по индексу параллелизм обычно
   не включается, а для полного скана — включается.

## Блок 12. Взгляд "по costам": как читать план руками

1. Возьмите любой Seq Scan из Блока 1 и вручную посчитайте примерный cost
   по формуле `seq_page_cost * pages + cpu_tuple_cost * rows` — сверьте
   с числом в EXPLAIN (`select relpages, reltuples from pg_class where
   relname='orders';`).
2. Найдите `random_page_cost` (`show random_page_cost;`, обычно 4.0) и
   обсудите, почему на SSD его часто снижают до 1.1 и как это меняет выбор
   между Seq Scan и Index Scan (`set random_page_cost = 1.1;` и повторите
   запрос из Блока 1 до создания индекса).

---

## Шпаргалка по командам

```sql
-- посмотреть все индексы и их размер
\di+

-- удалить все "экспериментальные" индексы и начать блок заново
select 'drop index ' || indexname || ';' from pg_indexes
where schemaname = 'public' and indexname not like '%_pkey';

-- визуально: только план без выполнения (быстро, не трогает данные)
explain (format text) <query>;

-- полный план с реальными числами (выполняет запрос!)
explain (analyze, buffers, format text) <query>;

-- для DML используйте explain (analyze, buffers) с осторожностью —
-- он реально выполнит insert/update/delete; оборачивайте в транзакцию
-- и делайте rollback, если хотите просто посмотреть план:
begin;
explain (analyze, buffers) update orders set status = 'shipped' where id = 1;
rollback;
```

## Порядок прохождения

Блоки 1-3 — must have, дают фундамент (seq/index scan, статистика,
составные индексы). Дальше можно в любом порядке по интересу: 4-5
(join/агрегация) обычно дают больше всего инсайтов про production-запросы,
6-8 — специализированные индексы, 9-12 — тонкости и матчасть по costам.
