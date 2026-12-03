-- V5: query/index optimization for list, feed, comment, follow and search endpoints.
--
-- Idempotency: every index is guarded with an information_schema.statistics lookup and
-- created through a prepared statement. Re-running the file after a partial failure is
-- therefore safe: existing indexes are skipped instead of failing with error 1061
-- (duplicate key name). The same guard applies on the existing 43-row database, where all
-- indexes are added in place without touching rows. On a fresh database V1-V4 run first and
-- these indexes are appended after them.
--
-- FULLTEXT / ngram: the address search uses MATCH ... AGAINST(... IN BOOLEAN MODE), which
-- tokenizes Korean text with the ngram parser. MySQL's ngram token size is a server-level
-- variable, not an index attribute. It must be 2 (the default, and the value observed on the
-- running MySQL 8.0.46 server: SELECT @@ngram_token_size = 2). If an operator changes it, the
-- index must be dropped and recreated so stored tokens match the new size.

-- ============================== restaurant address search ==============================
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'restaurant'
        AND index_name = 'idx_restaurant_address_ft') = 0,
    'ALTER TABLE `restaurant` ADD FULLTEXT INDEX `idx_restaurant_address_ft` (`address`) WITH PARSER ngram',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ============================== today-hot cold path ==============================
-- feed_like(created_at, feed_id): 24h like aggregation scans by time window.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'feed_like'
        AND index_name = 'idx_feed_like_created_at_feed') = 0,
    'ALTER TABLE `feed_like` ADD INDEX `idx_feed_like_created_at_feed` (`created_at`, `feed_id`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- restaurant_list_item(created_at, restaurant_id): 24h save aggregation scans by time window.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'restaurant_list_item'
        AND index_name = 'idx_list_item_created_at_restaurant') = 0,
    'ALTER TABLE `restaurant_list_item` ADD INDEX `idx_list_item_created_at_restaurant` (`created_at`, `restaurant_id`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ============================== feed list / detail ==============================
-- feeds(deleted_at, id): visible-feed pagination ordered by id desc.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'feeds'
        AND index_name = 'idx_feeds_deleted_id') = 0,
    'ALTER TABLE `feeds` ADD INDEX `idx_feeds_deleted_id` (`deleted_at`, `id`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- feeds(user_id, deleted_at, id): user feed pagination with soft-delete filter.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'feeds'
        AND index_name = 'idx_feeds_user_deleted_id') = 0,
    'ALTER TABLE `feeds` ADD INDEX `idx_feeds_user_deleted_id` (`user_id`, `deleted_at`, `id`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- feeds(restaurant_id, deleted_at, id): restaurant feed pagination with soft-delete filter.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'feeds'
        AND index_name = 'idx_feeds_restaurant_deleted_id') = 0,
    'ALTER TABLE `feeds` ADD INDEX `idx_feeds_restaurant_deleted_id` (`restaurant_id`, `deleted_at`, `id`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ============================== likes / comments / follows ==============================
-- feed_like(feed_id, created_at): recent-like counts per feed page.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'feed_like'
        AND index_name = 'idx_feed_like_feed_created') = 0,
    'ALTER TABLE `feed_like` ADD INDEX `idx_feed_like_feed_created` (`feed_id`, `created_at`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- feed_comment(feed_id, deleted_at, created_at): visible comment list ordered by insertion.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'feed_comment'
        AND index_name = 'idx_feed_comment_feed_deleted_created') = 0,
    'ALTER TABLE `feed_comment` ADD INDEX `idx_feed_comment_feed_deleted_created` (`feed_id`, `deleted_at`, `created_at`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- follow(following_id, created_at): follower list and recent-follower counts per user.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'follow'
        AND index_name = 'idx_follow_following_created') = 0,
    'ALTER TABLE `follow` ADD INDEX `idx_follow_following_created` (`following_id`, `created_at`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- notification(receiver_id, is_read): unread count and read-state filters.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'notification'
        AND index_name = 'idx_notification_receiver_read') = 0,
    'ALTER TABLE `notification` ADD INDEX `idx_notification_receiver_read` (`receiver_id`, `is_read`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ============================== restaurant list pages ==============================
-- restaurant_list(deleted_at, created_at, id): global list pagination (newest first).
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'restaurant_list'
        AND index_name = 'idx_restaurant_list_deleted_created_id') = 0,
    'ALTER TABLE `restaurant_list` ADD INDEX `idx_restaurant_list_deleted_created_id` (`deleted_at`, `created_at`, `id`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- restaurant_list(user_id, deleted_at, created_at): per-user list pagination.
SET @sql = IF(
    (SELECT COUNT(*) FROM information_schema.statistics
      WHERE table_schema = DATABASE()
        AND table_name = 'restaurant_list'
        AND index_name = 'idx_restaurant_list_user_deleted_created') = 0,
    'ALTER TABLE `restaurant_list` ADD INDEX `idx_restaurant_list_user_deleted_created` (`user_id`, `deleted_at`, `created_at`)',
    'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
