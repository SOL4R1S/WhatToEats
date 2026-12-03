# Backend query / index / algorithm optimization

Before/After measurement report for the list, comment, follow, today-hot and restaurant-search
paths. Work was done on branch `perf/backend-query-optimization` off `main` (`be06fe4`) and is
committed locally as `606c65d`. Nothing was pushed, merged or deployed.

## 1. Environment and method

| Item | Value |
|---|---|
| Backend | Kotlin / Spring Boot 4.1, Java toolchain 25 |
| Runtime image | `eclipse-temurin:25-jre` (the host JDK 21 cannot run a toolchain-25 jar) |
| Database | MySQL 8.0.46 (`ngram_token_size=2`, `innodb_ft_min_token_size=3`) |
| Load generator | k6 v1.2.0 |
| Before artifact | `main` @ `be06fe4`, separate git worktree, packaged jar |
| After artifact | branch @ `606c65d`, packaged jar |

Both variants ran against the same MySQL server in separate schemas
(`whattoeat_perf_before`, `whattoeat_perf_after`) on separate ports (`18081`, `18082`), each
with its own seeded copy of the data. Each variant also used its own Redis instance
(`perf-redis-before` on 16380, `perf-redis-after` on 16381) because `RedisConfig` ignores
`spring.data.redis.database` and both applications otherwise share DB 0. Production Redis was
not reconfigured.

SQL logging was off for both variants: `show-sql=false`, `format_sql=false`,
`highlight_sql=false`, `use_sql_comments=false`, `org.hibernate.orm.jdbc.bind=WARN`,
`org.hibernate.orm.jdbc.extract=WARN`. Across all four k6 runs the application logs contained
zero `Hibernate: ` statements and zero `binding parameter` lines.

## 2. Result summary

Mean of two 10-VU / 30-second runs per variant:

| Variant | avg | p(95) | RPS | requests | failures |
|---|---:|---:|---:|---:|---:|
| Before | 58.84 ms | 180.32 ms | 134.74 | 9,378 | 22 (0.23%) |
| After | 46.43 ms | 117.35 ms | 165.89 | 11,423 | 19 (0.17%) |
| Change | -21.1% | -34.9% | +23.1% | | |

The remaining failures in both variants are `POST /api/v1/lists/{id}/items` returning 500 from
a pre-existing InnoDB gap-lock deadlock when list creation/deletion and item insertion run
concurrently. They were confirmed in the InnoDB deadlock section and are unrelated to this
change. Before-fix After runs additionally showed `PUT /api/v1/notifications/{id}/read` 500s
from lazy loading with OSIV disabled. After the fetch graph fix described in section 6 the
notification failures are zero and the only failures left match the Before variant.

## 3. Changed files

Main code:

- `domain/restaurantlist/repository/RestaurantListSummary.kt` (new DTO projection)
- `domain/restaurantlist/repository/RestaurantListRepository.kt` (summary projections, fetch joins, batch item fetch)
- `domain/restaurantlist/repository/RestaurantListItemRepository.kt` (fetch `item.restaurant`)
- `domain/restaurantlist/repository/SavedRestaurantListRepository.kt` (visible-list page query, batch fetch)
- `domain/restaurantlist/service/RestaurantListService.kt`, `SavedRestaurantListService.kt`
- `domain/restaurantlist/controller/RestaurantListController.kt` (explicit id-desc sort, detail fetch)
- `domain/restaurantlist/dto/RestaurantListResponse.kt`, `SavedRestaurantListResponse.kt`
- `domain/comment/repository/CommentRepository.kt` (`@EntityGraph`, soft-delete filter, id order)
- `domain/follow/controller/FollowController.kt`, `service/FollowService.kt`, `repository/FollowRepository.kt` (one IN query per page)
- `domain/notification/repository/NotificationRepository.kt` (fetch graph for mark-as-read)
- `domain/restaurant/repository/RestaurantRepository.kt`, `service/RestaurantService.kt` (ngram FULLTEXT address search)
- `resources/application.yaml.example` (OSIV off, production-like logging)
- `resources/db/migration/V5__perf_query_indexes.sql` (new)

Tooling and tests:

- `scripts/perf/seed_perf_data.py` (deterministic seed and cleanup)
- `src/test/resources/application.yml` (`open-in-view: false`)
- `FollowControllerTest`, `RestaurantListControllerTest`, `SavedRestaurantListRepositoryTest`,
  `RestaurantListItemServiceTest`, `RestaurantListServiceTest`, `SavedRestaurantListServiceTest`

## 4. Algorithm review

### Fixed

| Candidate | Finding | Fix | Reason |
|---|---|---|---|
| List pages `/lists`, `/lists/all`, `/lists/users/{id}`, `/lists/others` | 1 + 2N access: one page query, then per row an items query and a user query (`items.size` and `user.nickname` in the response mapper) | One DTO projection per page that joins `user` and computes the item count in SQL | Removes the dominant query count at any page size and keeps the exact response fields |
| List detail | Items, item restaurants and author loaded lazily while the controller built the DTO | `findByIdAndUserIdWithItems` / `findByIdWithItems` with `join fetch` for user, items and item.restaurant | OSIV is now off, so all data needed by the response must be fetched inside the service transaction |
| List copy | One `save` per copied item | `saveAll` in one batch, one flush | Removes O(items) round trips per copy |
| List update response | Returned a partially loaded entity that the controller serialized | Re-read the graph with `findByIdWithItems` inside the update transaction | Previously relied on OSIV; also makes the response consistent after flush |
| Saved lists `/restaurant_lists/saved` | 48 queries per page: saved rows, then per row list, user and items | One page query with `join fetch restaurantList` plus one batch fetch of the page's lists with items | Keeps saved-at ordering and hides soft-deleted lists at query level |
| Comments `/feeds/{feedId}/comments` | Author lazy-loaded per comment plus a separate feed/count path | `@EntityGraph(["user"])`, `deleted_at IS NULL`, `order by id` | Single query for visible comments; soft-deleted comments no longer returned |
| Follow lists | `isFollowing` executed once per rendered user | One `IN` query per page that returns the subset actually followed | O(1) queries instead of O(page size) |
| Address search | `LIKE '%term%'` full scan | ngram FULLTEXT `MATCH ... AGAINST` for 2+ character terms, then exact substring filter, with the old LIKE path as fallback | Index-backed candidate lookup; FILTER keeps LIKE-equivalent results |
| Notification mark-as-read | Entity returned to the controller with lazy `actor`, `feed`, `restaurantList` | `@EntityGraph(["actor", "feed", "restaurantList"])` on `findByIdAndReceiverId` | Correctness regression exposed by `open-in-view: false`; found by the first After load run (113 failures) and fixed before the reported runs |

### Reviewed and intentionally skipped

| Candidate | Finding | Decision | Reason |
|---|---|---|---|
| Today-hot cold aggregation | Three DB round trips: like/save/feed `UNION ALL` aggregate with `GROUP BY` and `LIMIT`, then `findAllById` for display | Keep | Aggregation already runs in SQL and only returns three ids. The new `feed_like(created_at, feed_id)` and `restaurant_list_item(created_at, restaurant_id)` indexes cover the cold path. It is cached for 10 minutes, so no in-memory rewrite is justified |
| Today-hot warm path | One Redis read plus one `findAllById` | Keep | Already minimal; measured 2 queries warm vs 3 cold |
| `RecommendService` filtering and Haversine | In-memory filter/sort over the Kakao candidate list, Haversine per candidate | Keep | The candidate list is request-bounded (Kakao search results), not a DB scan; complexity is O(N) with small N and no per-item repository call |
| `FeedService` recommendation ranking | 300 candidates, six aggregate queries, spotlight selection, score computed once before sorting | Keep | Already batched: comment counts, liked ids, second-degree authors and spotlight counts are set-based; scores are precomputed to avoid recomputation inside the comparator |
| Feed spotlight interleaving and de-duplication | Single pass with a `HashSet` of ids plus `ArrayDeque` | Keep | O(N) with N = candidate page size; no nested loop |
| Category mapping | String split and `when` per candidate | Keep | Constant work per candidate; no DB access |
| List item count in the summary projection | Correlated count subquery per list row inside one SQL statement | Keep | One round trip at page size <= 20, covered by `restaurant_list_item(list_id)`; replacing it with `LEFT JOIN ... GROUP BY` would complicate the count query for negligible gain |
| `GET /api/v1/restaurants` | `findAll()` with no paging | Keep contract, no projection | The frontend/mobile app consumes the full array; adding paging would change the contract. See section 7 |

## 5. Query counts per changed endpoint

Measured with MySQL `general_log` (`log_output=TABLE`), one authenticated request per endpoint,
counting `SELECT` statements only, with the seeded dataset and the variant's own Redis instance.

| Endpoint | Before | After |
|---|---:|---:|
| `GET /api/v1/lists?size=10` | 14 | 3 |
| `GET /api/v1/lists/all?size=10` | 23 | 3 |
| `GET /api/v1/lists/users/11001?size=10` | 14 | 3 |
| `GET /api/v1/lists/others?size=10` | 23 | 3 |
| `GET /api/v1/lists/420001` | 24 | 2 |
| `GET /api/v1/restaurant_lists/saved?size=10` | 48 | 4 |
| `GET /api/v1/feeds/100002/comments` | 7 | 2 |
| `GET /api/v1/follows/followings?size=20` | 24 | 5 |
| `GET /api/v1/restaurants/search?address=해운` | 2 | 2 |
| `GET /api/v1/restaurants/today-hot` cold | 3 | 3 |
| `GET /api/v1/restaurants/today-hot` warm | 2 | 2 |

## 6. V5 migration

`V5__perf_query_indexes.sql` adds twelve indexes:

| Table | Index |
|---|---|
| `restaurant` | `idx_restaurant_address_ft` FULLTEXT(`address`) WITH PARSER ngram |
| `feed_like` | `idx_feed_like_created_at_feed` (`created_at`, `feed_id`) |
| `restaurant_list_item` | `idx_list_item_created_at_restaurant` (`created_at`, `restaurant_id`) |
| `feeds` | `idx_feeds_deleted_id` (`deleted_at`, `id`) |
| `feeds` | `idx_feeds_user_deleted_id` (`user_id`, `deleted_at`, `id`) |
| `feeds` | `idx_feeds_restaurant_deleted_id` (`restaurant_id`, `deleted_at`, `id`) |
| `feed_like` | `idx_feed_like_feed_created` (`feed_id`, `created_at`) |
| `feed_comment` | `idx_feed_comment_feed_deleted_created` (`feed_id`, `deleted_at`, `created_at`) |
| `follow` | `idx_follow_following_created` (`following_id`, `created_at`) |
| `notification` | `idx_notification_receiver_read` (`receiver_id`, `is_read`) |
| `restaurant_list` | `idx_restaurant_list_deleted_created_id` (`deleted_at`, `created_at`, `id`) |
| `restaurant_list` | `idx_restaurant_list_user_deleted_created` (`user_id`, `deleted_at`, `created_at`) |

Every statement is guarded by an `information_schema.statistics` lookup and executed through a
prepared statement. Existing indexes are skipped instead of raising error 1061, so a partially
applied migration can be re-run. Verified:

- On the existing 43-restaurant copy, all V5 indexes were dropped, then V5 ran in 0.49 s. Row
  counts were unchanged (`users=11`, `restaurant=43`, `feeds=0`) and all 12 indexes existed.
- Running V5 a second time on the same database succeeded with no errors and no duplicates.
- Flyway applied V5 on the measurement database (`flyway_schema_history` row 5, checksum
  1753153363) and the application started with `ddl-auto: validate`.

ngram behavior: `ngram_token_size` is a server variable and was 2 on the measurement server, so
two-character Korean terms are indexed. `MATCH ... AGAINST(... IN BOOLEAN MODE)` tokenizes the
term into two-character tokens and can match more rows than a literal substring, so the service
filters candidates with `contains(term, ignoreCase = true)` and falls back to the LIKE query
when no exact candidate remains. Equivalence was checked on the 63-restaurant seeded corpus:

| Term | LIKE rows | FULLTEXT rows |
|---|---:|---:|
| 해운 | 6 | 6 |
| 수영 | 6 | 6 |
| 강남 | 4 | 4 |
| 원주 | 47 | 47 |

`EXPLAIN` for the production query shape uses `idx_restaurant_address_ft` (`type=fulltext`).

## 7. Configuration and transaction boundaries

- `spring.jpa.open-in-view: false` in `application.yaml.example` and in the test configuration.
- `show-sql: false`, `format_sql: false`, `highlight_sql: false`, `use_sql_comments: false`,
  bind/extract logging at `WARN`, transaction interceptor at `INFO`.
- The generated `application.yaml` used by the measurement jars contains the same values (the
  file is gitignored and was not committed).

Places that needed an explicit boundary or projection once OSIV was off:

- `NotificationService.markAsRead` returns an entity that the controller maps after the
  transaction. The repository now fetches `actor`, `feed` and `restaurantList` eagerly for that
  lookup. Without it the first After load run produced 113 `LazyInitializationException` 500s on
  `PUT /api/v1/notifications/{id}/read`; after the fix there were none.
- `RestaurantListService.findDetailByIdAndUserId` and `findById` return a fetch-joined graph;
  `update` re-reads the graph before returning.
- All list page responses are DTO projections (`RestaurantListSummary`), so no entity collection
  is touched after commit.
- Saved-list content is assembled from a batch fetch inside the read-only service method.
- Comment and follow DTO mapping stays inside their read-only service transactions and uses
  entity graphs / set-based lookups.

The full test suite runs with OSIV disabled.

## 8. Contracts and behavior kept

- No response class, field name, pagination parameter or page wrapper changed.
- `/lists` keeps newest-id-first ordering (`Sort.by(DESC, "id")` was made explicit because the
  projection query has no derived-query name to carry `OrderByIdDesc`).
- `GET /api/v1/restaurants` remains an unpaged `findAll()` returning the full list. Paging it
  would break the frontend/mobile contract; no safe projection was applied because the entity
  has no lazy associations used by the response.
- Public list detail and saved lists now hide soft-deleted lists (previously they could be
  returned). This matches the soft-delete rule already applied elsewhere.
- Comment counts in feed responses still include soft-deleted comments, while the comment list
  now hides them. That inconsistency pre-existed and was left unchanged to avoid altering feed
  ordering.
- Today-hot aggregation still includes soft-deleted feeds, unchanged.
- `RedisConfig` ignoring `spring.data.redis.database` was left unchanged; isolated Redis
  instances were used for measurement instead of changing runtime behavior.

## 9. Verification

- `cd Backend && ./gradlew test --rerun-tasks` -> 344 tests, 0 failures, 0 errors, 0 skipped.
- `./gradlew bootJar -x test` -> After jar used for measurement.
- V5 idempotency and 43-row behavior as described in section 6.
- Address-search equivalence as described in section 6.

### Dataset

`Backend/scripts/perf/seed_perf_data.py` writes deterministic SQL. All seeded ids start at fixed
constants (users 10001, restaurants 10001, feeds 100001, ...), so `--cleanup` deletes only seeded
rows. Seeded totals on top of the 43-restaurant baseline:

| Table | Rows |
|---|---:|
| users | 333 |
| restaurant | 63 |
| feeds | 5,200 |
| feed_like | 21,000 |
| feed_comment | 21,000 |
| restaurant_list | 340 |
| restaurant_list_item | 1,925 |
| follow | 8,025 |
| notification | 8,102 |
| saved_restaurant_list | 1,520 |

### k6 command

Each run restored the seeded snapshot, flushed the variant's Redis, started a fresh application
container, deleted `today-hot:v1`, then ran:

```sh
WHATTOEAT_BASE_URL=http://127.0.0.1:<18081|18082> \
WHATTOEAT_DEVICE_KEY=perf-query-primary \
WHATTOEAT_PEER_DEVICE_KEY=perf-query-peer01 \
k6 run --vus 10 --duration 30s \
  --summary-export=/tmp/k6-<variant>-<run>.json \
  --out json=/tmp/k6-<variant>-<run>.jsonl \
  /home/ubuntu/k6-whattoeat-all.js
```

### Per-run results

| Run | avg | p(95) | requests | RPS | failures |
|---|---:|---:|---:|---:|---:|
| Before 1 | 57.43 ms | 177.15 ms | 4,849 | 138.16 | 12 |
| Before 2 | 60.25 ms | 183.49 ms | 4,529 | 131.32 | 10 |
| After 1 | 47.48 ms | 119.67 ms | 5,522 | 161.76 | 10 |
| After 2 | 45.38 ms | 115.03 ms | 5,901 | 170.01 | 9 |

### Touched endpoints (mean of two runs)

| Endpoint | Before avg | Before p(95) | Before RPS | After avg | After p(95) | After RPS |
|---|---:|---:|---:|---:|---:|---:|
| `GET /api/v1/lists` | 61.0 ms | 109.7 ms | 3.03 | 32.3 ms | 66.8 ms | 3.65 |
| `GET /api/v1/lists/all` | 76.2 ms | 128.9 ms | 2.90 | 35.6 ms | 75.9 ms | 3.52 |
| `GET /api/v1/lists/users/{userId}` | 64.8 ms | 109.6 ms | 2.90 | 32.1 ms | 61.9 ms | 3.52 |
| `GET /api/v1/lists/others` | 70.8 ms | 129.5 ms | 2.90 | 33.6 ms | 64.9 ms | 3.52 |
| `GET /api/v1/lists/{id}` | 36.3 ms | 67.9 ms | 2.90 | 28.2 ms | 56.5 ms | 3.52 |
| `GET /api/v1/restaurant_lists/saved` | 186.6 ms | 338.8 ms | 3.03 | 67.6 ms | 147.1 ms | 3.65 |
| `GET /api/v1/feeds/{feedId}/comments` | 30.3 ms | 57.3 ms | 5.80 | 35.4 ms | 73.9 ms | 7.03 |
| `GET /api/v1/follows/followings` | 160.8 ms | 292.7 ms | 2.90 | 52.7 ms | 110.1 ms | 3.52 |
| `GET /api/v1/restaurants/today-hot` | 28.8 ms | 96.8 ms | 2.90 | 27.0 ms | 86.5 ms | 3.52 |
| `GET /api/v1/restaurants/search` | 20.7 ms | 52.5 ms | 2.90 | 19.8 ms | 54.2 ms | 3.52 |

The After variant handled about 23% more requests in the same window, so per-endpoint latency
numbers include more queueing than Before. The comment endpoint dropped from 7 queries to 2 but
showed no latency win under this mixed load (30.3 -> 35.4 ms avg), and search latency was flat
because the corpus is only 63 restaurants and the endpoint already used 2 queries. The list,
saved-list and follow endpoints show the query-count reduction directly.

## 10. Cleanup proof

After the runs, `python3 Backend/scripts/perf/seed_perf_data.py --cleanup` was applied to the
After database:

| Table | Seeded | After cleanup |
|---|---:|---:|
| users | 333 | 11 |
| restaurant | 63 | 43 |
| feeds | 5,200 | 0 |
| feed_like | 21,000 | 0 |
| feed_comment | 21,000 | 0 |
| restaurant_list | 340 | 0 |
| restaurant_list_item | 1,925 | 0 |
| follow | 8,025 | 0 |
| notification | 8,102 | 2 |
| saved_restaurant_list | 1,520 | 0 |

The live `whattoeat` database still matches its pre-work baseline: users 11, restaurant 43,
feeds 0, feed_like 0, feed_comment 0, restaurant_list 0, follow 0, notification 2. Live Redis
keys are unchanged (`refresh:16`-`refresh:19`, `refresh:22`, `refresh:23`, `notification-stream`),
and `today-hot:v1` regenerated normally after the key used during measurement was removed.

Measurement resources removed: both application containers, both Redis containers, the
`whattoeat_perf_before` / `whattoeat_perf_after` / `whattoeat_scratch` schemas, the `perf` DB
user, both upload directories, and the temporary Before worktree. MySQL was restored to
`general_log=0`, `log_output=FILE`.

## 11. Limitations

- k6, both applications and MySQL ran on one host, so absolute latency and RPS reflect a
  contention-heavy single machine rather than production capacity. The Before/After delta is
  still measured under identical conditions.
- `/home/ubuntu/k6-whattoeat-all.js` covers 54 of 65 routes (all GETs plus the mutating routes it
  cleans up). Routes outside the script are covered only by unit/integration tests.
- The seeded corpus has 63 restaurants (43 baseline plus 20 address variants), so FULLTEXT
  gains are bounded by a small table. Index usage was verified with `EXPLAIN` and result
  equivalence, not with a large search corpus.
- The `POST /lists/{id}/items` deadlock is pre-existing and was not fixed; it is counted as a
  failure in both variants.
