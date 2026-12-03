# Backend query / index / algorithm optimization

Before/After measurement and follow-up address-search contract audit for the list, comment,
follow, today-hot and restaurant-search paths. Work was done on branch
`perf/backend-query-optimization` off `main` (`be06fe4`). Nothing was pushed, merged or deployed.

## 1. Environment and provenance

| Item | Value |
|---|---|
| Actual commit workspace | `/home/ubuntu/WhatToEat` |
| Branch | `perf/backend-query-optimization` |
| Base | `main` @ `be06fe4` (identical to `origin/main` at the time of work) |
| Feature commits | `606c65d` (list/comment/follow N+1 removal and V5 indexes), `35e76f7` (initial report), `1f8845c` (FULLTEXT address-search contract fix and TDD tests) |
| Before artifact | `main` @ `be06fe4`, packaged jar `/tmp/WhatToEat-before.jar` |
| After artifact | branch @ `1f8845c`, packaged jar `/tmp/WhatToEat-after.jar` |
| Backend | Kotlin / Spring Boot 4.1, Java toolchain 25 |
| Runtime image | `eclipse-temurin:25-jre` (the host JDK 21 cannot run a toolchain-25 jar) |
| Database | MySQL 8.0.46 (`ngram_token_size=2`, `innodb_ft_min_token_size=3`) |
| Load generator | k6 v1.2.0 |

The shell for this task was opened in the separate worktree
`/home/ubuntu/orca/workspaces/WhatToEat/darter` (branch `SOL4R1S/darter` @ `be06fe4`, clean).
That worktree contains none of the feature commits and no changes from this task. All git reads,
edits and local commits were performed in `/home/ubuntu/WhatToEat` on
`perf/backend-query-optimization`. There is no remote branch for the feature branch and no commit
from this task exists in the darter worktree.

Both variants ran against the same MySQL server in separate schemas
(`whattoeat_perf_before`, `whattoeat_perf_after`) on separate ports (`18081`, `18082`), each
with its own seeded copy of the data. Each variant also used its own Redis instance
(`perf-redis-before` on 16380, `perf-redis-after` on 16381) because `RedisConfig` ignores
`spring.data.redis.database` and both applications would otherwise share DB 0. Production Redis
was not reconfigured.

SQL logging was off for both variants: `show-sql=false`, `format_sql=false`,
`highlight_sql=false`, `use_sql_comments=false`, `org.hibernate.orm.jdbc.bind=WARN`,
`org.hibernate.orm.jdbc.extract=WARN`. Across all four k6 runs the application logs contained
zero `Hibernate: ` statements and zero `binding parameter` lines.

## 2. Result summary

Mean of two 10-VU / 30-second runs per variant:

| Variant | avg | p(95) | RPS | requests | HTTP failures |
|---|---:|---:|---:|---:|---:|
| Before | 58.45 ms | 183.42 ms | 135.89 | 9,596 | 20 (0.21%) |
| After | 44.47 ms | 111.75 ms | 172.00 | 11,842 | 20 (0.17%) |
| Change | -23.9% | -39.1% | +26.6% | | |

All four k6 runs exited with code `99`: the script thresholds failed because every run produced
exactly ten `POST /api/v1/lists/{id}/items` 500 responses from a pre-existing InnoDB deadlock
(20 failures across the two runs of each variant). This is the same failure count for Before and
After and is disclosed again in sections 9 and 11. Exit code 99 is therefore not a clean-pass
indicator for the full suite. The address-search-only k6 run had zero failures and exit code 0.

## 3. Changed files

Main code from `606c65d`:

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
- `resources/application.yaml.example` (OSIV off, production-like logging)
- `resources/db/migration/V5__perf_query_indexes.sql` (new)

Address-search contract fix in `1f8845c`:

- `domain/restaurant/service/RestaurantService.kt` reverted address search to the plain LIKE repository call. The FULLTEXT candidate path and the in-memory substring filter were removed.
- `domain/restaurant/repository/RestaurantRepository.kt` removed `searchByAddressFullText`.
- `resources/db/migration/V5__perf_query_indexes.sql` removed the restaurant address FULLTEXT index and its ngram comment. V5 now adds only the eleven indexes listed in section 6.
- `src/test/kotlin/com/whattoeat/domain/restaurant/service/RestaurantServiceTest.kt` adds two focused TDD tests for LIKE-result pass-through (hyphenated address and accent/case variants).
- `scripts/perf/k6-address-search.js` adds the reproducible address-search load script.

Tooling and tests from the earlier commits:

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
| Notification mark-as-read | Entity returned to the controller with lazy `actor`, `feed`, `restaurantList` | `@EntityGraph(["actor", "feed", "restaurantList"])` on `findByIdAndReceiverId` | Correctness regression exposed by `open-in-view: false`; found by the first After load run (113 failures) and fixed before the reported runs |

### Reverted after the contract audit

| Candidate | Finding | Decision | Reason |
|---|---|---|---|
| Address search FULLTEXT candidate lookup | `MATCH(address) AGAINST(term IN BOOLEAN MODE)` then `contains(term, ignoreCase=true)` was not equivalent to the existing `LIKE '%term%'` | Removed in `1f8845c`; address search uses the original LIKE call again | The candidate set is not a superset of LIKE. When FULLTEXT returned some rows but omitted others, the old fallback did not trigger, so the endpoint dropped rows the previous contract returned |

The audit used a scratch database with 18 adversarial addresses plus five accent/case variants,
utf8mb4 tables, `ngram_token_size=2` and collation `utf8mb4_0900_ai_ci`. Results:

- Stopwords: `at` is in InnoDB's default stopword list. LIKE returned rows; `MATCH` returned zero.
- Punctuation, whitespace and boolean syntax: terms containing `a-b`, `at&t`, `#`, `%` or spaces produced zero or a different candidate set under BOOLEAN MODE than under LIKE.
- Case and accent collation: LIKE on `Cafe Central` matched both `Cafe Central, Wien` and `CAFÉ CENTRAL, WIEN`. MATCH returned a different set, and the service's `String.contains(ignoreCase=true)` filter then removed the accented row because that filter is not accent-insensitive.
- ngram: the two-character tokenizer made `해운`-style terms indexable, but it did not make FULLTEXT equivalent to LIKE for stopwords, punctuation or accented text.
- Systematic scan: across 2,442 two-character-or-longer substrings, the service result diverged from SQL LIKE for `Sã`. SQL LIKE returned ids `5,6,8,20`; the FULLTEXT-plus-filter service returned only `20`.
- End-to-end check: with probe rows temporarily inserted and then deleted, the running After application returned exactly the SQL LIKE id set for `Cafe Central`, `CAFÉ`, `해운`, `수영`, `강남`, `원주`, `123-4` and `at` (`ALL_MATCH True`).

The two regression tests were red before the fix (2 failed) and pass after it. This is why the
FULLTEXT index was removed rather than retained with a fallback: an empty-result fallback cannot
repair a partial result.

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
| `GET /api/v1/restaurants` | `findAll()` with no paging | Keep contract, no projection | The frontend/mobile app consumes the full array; adding paging would change the contract. The endpoint measured 15.96 -> 14.86 ms avg on the 43-row table, so a paging change is not justified |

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

Address-search query counts were also spot-checked for `해운`, `Cafe Central` and `123-4`:
both variants issued 2 SELECTs for each request. This is the expected flat result after returning
to the original LIKE path.

## 6. V5 migration

`V5__perf_query_indexes.sql` adds eleven indexes and no address FULLTEXT index:

| Table | Index |
|---|---|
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
applied migration can be re-run. Verified on a scratch copy of the live 43-row database:

- First V5 pass took 0.35 s and added 11 indexes; a second pass took 0.07 s with no errors and no duplicates.
- Row counts before and after were unchanged: `users=11`, `restaurant=43`, `feeds=0`.
- No address FULLTEXT index exists after V5.
- Flyway recorded row 5 with checksum `12368949`; the application started with `ddl-auto: validate`.

On the existing database the migration only runs `ALTER TABLE ... ADD INDEX`, so it changes schema
metadata and does not rewrite or delete the 43 restaurant rows. Address search no longer depends
on `ngram_token_size` or on FULLTEXT behavior.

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
- Address search remains `findByAddressContainingIgnoreCase`, preserving SQL LIKE behavior for
  punctuation, whitespace, stopwords, case and accent collation. The FULLTEXT experiment was
  rejected because it reduced the result set on adversarial and accented data.
- Public list detail and saved lists now hide soft-deleted lists (previously they could be
  returned). This matches the soft-delete rule already applied elsewhere.
- Comment counts in feed responses still include soft-deleted comments, while the comment list
  now hides them. That inconsistency pre-existed and was left unchanged to avoid altering feed
  ordering.
- Today-hot aggregation still includes soft-deleted feeds, unchanged.
- `RedisConfig` ignoring `spring.data.redis.database` was left unchanged; isolated Redis
  instances were used for measurement instead of changing runtime behavior.

## 9. Verification

- `cd Backend && ./gradlew test --rerun-tasks` -> exit code 0, 346 tests, 0 failures, 0 errors, 0 skipped (50 suites).
- The two address-search regression tests failed before `1f8845c` and pass after it.
- `./gradlew bootJar -x test` -> After jar used for measurement, exit code 0.
- V5 idempotency, existing-database counts and Flyway checksum as described in section 6.
- End-to-end HTTP versus SQL LIKE check described in section 4 (`ALL_MATCH True`).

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

### Full-suite k6 command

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

All four runs exited with code `99`. The threshold failure is the ten-per-run
`POST /api/v1/lists/{id}/items` 500 deadlock described below, not a query-optimization error.

### Per-run results

| Run | avg | p(95) | requests | RPS | HTTP failures | k6 exit |
|---|---:|---:|---:|---:|---:|---:|
| Before 1 | 58.88 ms | 185.59 ms | 4,793 | 135.57 | 10 | 99 |
| Before 2 | 58.03 ms | 181.25 ms | 4,803 | 136.21 | 10 | 99 |
| After 1 | 42.20 ms | 104.10 ms | 6,205 | 179.47 | 10 | 99 |
| After 2 | 46.73 ms | 119.40 ms | 5,637 | 164.53 | 10 | 99 |

### Touched endpoints (mean of two runs)

RPS in this table is the endpoint request count across both 30-second runs divided by 60.

| Endpoint | Before avg | Before p(95) | Before RPS | After avg | After p(95) | After RPS |
|---|---:|---:|---:|---:|---:|---:|
| `GET /api/v1/lists` | 59.92 ms | 114.80 ms | 3.10 | 30.30 ms | 51.71 ms | 3.77 |
| `GET /api/v1/lists/all` | 77.74 ms | 142.68 ms | 2.97 | 33.44 ms | 66.86 ms | 3.63 |
| `GET /api/v1/lists/users/{userId}` | 60.37 ms | 102.44 ms | 2.97 | 32.99 ms | 64.49 ms | 3.63 |
| `GET /api/v1/lists/others` | 65.44 ms | 117.70 ms | 2.97 | 35.43 ms | 74.14 ms | 3.63 |
| `GET /api/v1/lists/{id}` | 32.52 ms | 54.96 ms | 2.97 | 28.73 ms | 60.84 ms | 3.63 |
| `GET /api/v1/restaurant_lists/saved` | 191.71 ms | 340.92 ms | 3.10 | 66.33 ms | 146.59 ms | 3.77 |
| `GET /api/v1/feeds/{feedId}/comments` | 30.68 ms | 62.69 ms | 5.93 | 32.57 ms | 64.30 ms | 7.27 |
| `GET /api/v1/follows/followings` | 160.75 ms | 318.99 ms | 2.97 | 56.25 ms | 135.82 ms | 3.63 |
| `GET /api/v1/restaurants/today-hot` | 27.97 ms | 79.66 ms | 2.97 | 25.86 ms | 66.54 ms | 3.63 |
| `GET /api/v1/restaurants/search` | 20.60 ms | 61.17 ms | 2.97 | 20.47 ms | 57.69 ms | 3.63 |

The After variant handled 26.6% more requests in the same window, so per-endpoint latency
numbers include more queueing than Before. The comment endpoint dropped from 7 queries to 2 but
showed no latency win under this mixed load (30.68 -> 32.57 ms avg), and the name-search endpoint
was flat. The list, saved-list and follow endpoints show the query-count reduction directly.

### Address-search-only k6

```sh
WHATTOEAT_BASE_URL=http://127.0.0.1:<18081|18082> \
k6 run --vus 5 --duration 20s \
  --summary-export=/tmp/k6-address-<variant>.json \
  Backend/scripts/perf/k6-address-search.js
```

The script cycles through `해운`, `수영`, `강남`, `원주`, `Cafe Central` and `123-4`.

| Variant | avg | p(95) | RPS | requests | failures | k6 exit |
|---|---:|---:|---:|---:|---:|---:|
| Before | 5.16 ms | 9.25 ms | 938.75 | 18,778 | 0 | 0 |
| After | 5.06 ms | 8.89 ms | 956.96 | 19,143 | 0 | 0 |

Latency is flat, as expected after reverting to the original LIKE query. The After run did not
use a FULLTEXT index for address search.

### Existing 500 failures

Every full-suite run logged exactly ten 500s on `POST /api/v1/lists/{id}/items`. The application
logs show InnoDB deadlocks from concurrent list create/delete and item insert. The same count
appears in Before and After. The notification 500s from the first OSIV-disabled After attempt
(113 `LazyInitializationException`s) are not present in the reported runs. The 500s explain the
k6 exit code 99 and are not hidden by the improved aggregate latency.

## 10. Cleanup proof

Cleanup was applied to both measurement schemas, then the measurement schemas, database user,
containers and upload directories were removed.

| Table | Live baseline | Before DB after cleanup | After DB after cleanup |
|---|---:|---:|---:|
| users | 11 | 11 | 11 |
| restaurant | 43 | 43 | 43 |
| feeds | 0 | 0 | 0 |
| feed_like | 0 | 0 | 0 |
| feed_comment | 0 | 0 | 0 |
| restaurant_list | 0 | 0 | 0 |
| restaurant_list_item | 0 | 0 | 0 |
| follow | 0 | 0 | 0 |
| notification | 2 | 2 | 2 |
| saved_restaurant_list | 0 | 0 | 0 |

Final state checks:

- Only `whattoeat` remains among `whattoeat%` schemas. `whattoeat_perf_before`, `whattoeat_perf_after`, `whattoeat_scratch` and the probe schema were dropped.
- The `perf` MySQL user was dropped.
- `perf-before`, `perf-after`, `perf-redis-before` and `perf-redis-after` containers were removed. The original `whattoeat-backend`, `whattoeat-mysql`, `whattoeat-redis` and `whattoeat-caddy` containers remain up.
- `/tmp/perf-uploads-before` and `/tmp/perf-uploads-after` were removed.
- MySQL was restored to `general_log=0`, `log_output=FILE`.
- Live Redis has 7 keys: `notification-stream`, `refresh:16`, `refresh:17`, `refresh:18`, `refresh:19`, `refresh:22`, `refresh:23`, matching the pre-work key set.
- Live backend health check `GET /api/v1/restaurants` returned HTTP 200 after cleanup.

## 11. Limitations

- k6, both applications and MySQL ran on one host, so absolute latency and RPS reflect a
  contention-heavy single machine rather than production capacity. The Before/After delta is
  still measured under identical conditions.
- `/home/ubuntu/k6-whattoeat-all.js` covers 54 of 65 routes (all GETs plus the mutating routes it
  cleans up). Routes outside the script are covered only by unit/integration tests.
- The seeded corpus has 63 restaurants (43 baseline plus 20 address variants), so the search
  measurement is intentionally small. Address behavior was checked against adversarial terms and
  exact SQL LIKE result sets; no FULLTEXT performance claim is made because the FULLTEXT path was
  removed.
- The `POST /lists/{id}/items` deadlock is pre-existing and was not fixed; it is counted as a
  failure in both variants and causes k6 exit code 99.
- The first FULLTEXT probe used a `mysql` client with a latin1 default, which corrupted accented
  literals, and one early contract SQL used a suffix-only LIKE pattern. Both probe runs were
  discarded. All results above come from reruns using `--default-character-set=utf8mb4` and the
  corrected `LIKE '%term%'` shape.
