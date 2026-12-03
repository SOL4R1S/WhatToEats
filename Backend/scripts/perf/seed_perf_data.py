#!/usr/bin/env python3
"""Generate a deterministic performance dataset for the WhatToEat backend.

The output is plain SQL on stdout. Pipe it into the target MySQL database:

    python3 Backend/scripts/perf/seed_perf_data.py > /tmp/perf-seed.sql
    docker exec -i -e MYSQL_PWD=... whattoeat-mysql \
        mysql -uroot --default-character-set=utf8mb4 whattoeat_perf_before < /tmp/perf-seed.sql

Use --cleanup to emit only the DELETE statements that remove the seeded rows.
All seeded ids start at the constants below so cleanup never touches real rows.
"""

import argparse
import hashlib
from datetime import datetime, timedelta, timezone


SEED_USER_START = 10001
SEED_USER_COUNT = 320
PRIMARY_USER_ID = 11001
PEER_USER_ID = 11002
RESTAURANT_VARIANT_START = 10001
RESTAURANT_VARIANT_COUNT = 20
FEED_START = 100001
FEED_COUNT = 5200
LIKE_START = 200001
LIKE_COUNT = 21000
COMMENT_START = 300001
COMMENT_COUNT = 21000
LIST_START = 400001
SEED_LIST_COUNT = 320
PRIMARY_LIST_START = 420001
PRIMARY_LIST_COUNT = 15
PEER_LIST_START = 430001
PEER_LIST_COUNT = 5
ITEM_START = 500001
FOLLOW_START = 600001
FOLLOW_COUNT = 8000
NOTIFICATION_START = 700001
NOTIFICATION_COUNT = 8000
SAVED_START = 800001
SAVED_COUNT = 1500

KST = timezone(timedelta(hours=9))
MOODS = ("DATE", "FAMILY", "FRIENDS", "GROUP", "NIGHT", "SOLO")
CATEGORIES = ("KOREAN", "JAPANESE", "WESTERN", "CHINESE", "CAFE", "CHICKEN")


def q(value):
    """Quote a SQL string. Seeded values are plain ASCII/Korean, no embedded quotes."""
    if value is None:
        return "NULL"
    return "'" + str(value).replace("\\", "\\\\").replace("'", "''") + "'"


def ts(value):
    return "'" + value.strftime("%Y-%m-%d %H:%M:%S.%f") + "'"


def anon_login_id(device_key):
    digest = hashlib.sha256(device_key.strip().encode("utf-8")).hexdigest()
    return "anon:" + digest[:40]


def insert(table, columns, rows, chunk=400):
    if not rows:
        return
    head = f"INSERT INTO `{table}` ({', '.join('`' + c + '`' for c in columns)}) VALUES\n"
    for offset in range(0, len(rows), chunk):
        batch = rows[offset:offset + chunk]
        print(head + ",\n".join(batch) + ";")


def build_rows(now):
    users = []
    for index in range(SEED_USER_COUNT):
        user_id = SEED_USER_START + index
        created = now - timedelta(days=300 - index)
        users.append(
            f"({user_id},{ts(created)},{q('')},NULL,{q('perf-seed-' + str(user_id))},"
            f"{q('perf-use-' + str(user_id))},NULL,NULL,'ANONYMOUS','USER')"
        )
    users.append(
        f"({PRIMARY_USER_ID},{ts(now - timedelta(days=120))},{q('')},NULL,"
        f"{q(anon_login_id('perf-query-primary'))},{q('perf-primary')},NULL,NULL,'ANONYMOUS','USER')"
    )
    users.append(
        f"({PEER_USER_ID},{ts(now - timedelta(days=120))},{q('')},NULL,"
        f"{q(anon_login_id('perf-query-peer01'))},{q('perf-peer')},NULL,NULL,'ANONYMOUS','USER')"
    )

    restaurants = []
    variants = [
        ("부산광역시 해운대구 우동", "해운대"),
        ("부산광역시 해운대구 중동", "해운대"),
        ("부산광역시 수영구 광안동", "수영구"),
        ("부산광역시 수영구 남천동", "수영구"),
        ("서울특별시 강남구 역삼동", "강남구"),
        ("서울특별시 강남구 논현동", "강남구"),
        ("강원특별자치도 원주시 반곡동", "원주"),
        ("강원특별자치도 원주시 지정면", "원주"),
    ]
    for index in range(RESTAURANT_VARIANT_COUNT):
        restaurant_id = RESTAURANT_VARIANT_START + index
        base_address, region = variants[index % len(variants)]
        address = f"{base_address} {100 + index}"
        restaurants.append(
            f"({restaurant_id},{ts(now - timedelta(days=400))},{q(address)},"
            f"{q(CATEGORIES[index % len(CATEGORIES)])},{q('perf-place-' + str(restaurant_id))},"
            f"{37.5 + (index % 10) * 0.01:.6f},{127.0 + (index % 10) * 0.01:.6f},"
            f"{q('perf-restaurant-' + str(restaurant_id))},{q('02-0000-' + str(1000 + index))},"
            f"{q('perf-region1')},{q(region)},NULL,NULL,{q(address)})"
        )

    feed_rows = []
    likes_per_feed = {}
    for index in range(FEED_COUNT):
        feed_id = FEED_START + index
        user_id = SEED_USER_START + (index % SEED_USER_COUNT)
        if index % 97 == 0:
            restaurant_id = RESTAURANT_VARIANT_START + (index % RESTAURANT_VARIANT_COUNT)
        else:
            restaurant_id = 1 + (index % 43)
        created = now - timedelta(minutes=index * 7)
        deleted_at = ts(created + timedelta(hours=1)) if index % 50 == 0 else "NULL"
        like_count = 4 + (1 if index < 200 else 0)
        likes_per_feed[feed_id] = like_count
        feed_rows.append(
            f"({feed_id},{ts(created)},{q('perf feed content ' + str(feed_id))},NULL,{like_count},"
            f"{q(MOODS[index % len(MOODS)])},{ts(created)},{restaurant_id},{user_id},{deleted_at})"
        )

    like_rows = []
    like_id = LIKE_START
    for index in range(FEED_COUNT):
        feed_id = FEED_START + index
        restaurant_id = 1 + (index % 43)
        recent = index % 10 == 0
        created = now - timedelta(minutes=index % 600) if recent else now - timedelta(days=2 + index % 29)
        for slot in range(likes_per_feed[feed_id]):
            user_id = SEED_USER_START + ((index * 5 + slot) % SEED_USER_COUNT)
            like_rows.append(f"({like_id},{ts(created)},{feed_id},{user_id})")
            like_id += 1
    assert like_id - LIKE_START == LIKE_COUNT, like_id - LIKE_START

    comment_rows = []
    comment_id = COMMENT_START
    for index in range(FEED_COUNT):
        feed_id = FEED_START + index
        feed_created = now - timedelta(minutes=index * 7)
        for slot in range(4 + (1 if index < 200 else 0)):
            user_id = SEED_USER_START + ((index * 7 + slot) % SEED_USER_COUNT)
            created = feed_created + timedelta(minutes=slot + 1)
            deleted_at = ts(created + timedelta(hours=2)) if comment_id % 40 == 0 else "NULL"
            comment_rows.append(
                f"({comment_id},{ts(created)},{q('perf comment ' + str(comment_id))},{feed_id},{user_id},{deleted_at})"
            )
            comment_id += 1
    assert comment_id - COMMENT_START == COMMENT_COUNT, comment_id - COMMENT_START

    list_rows = []
    for index in range(SEED_LIST_COUNT):
        list_id = LIST_START + index
        user_id = SEED_USER_START + index
        created = now - timedelta(minutes=index * 11)
        deleted_at = ts(created + timedelta(hours=3)) if index % 64 == 0 else "NULL"
        list_rows.append(
            f"({list_id},{ts(created)},{q('perf list description ' + str(list_id))},"
            f"{q(MOODS[index % len(MOODS)])},{q('perf-list-' + str(list_id))},{ts(created)},{user_id},{deleted_at})"
        )
    for index in range(PRIMARY_LIST_COUNT):
        list_id = PRIMARY_LIST_START + index
        created = now - timedelta(days=30 - index)
        list_rows.append(
            f"({list_id},{ts(created)},{q('perf primary list ' + str(list_id))},"
            f"{q(MOODS[index % len(MOODS)])},{q('perf-primary-list-' + str(list_id))},{ts(created)},{PRIMARY_USER_ID},NULL)"
        )
    for index in range(PEER_LIST_COUNT):
        list_id = PEER_LIST_START + index
        created = now - timedelta(days=10 + index)
        list_rows.append(
            f"({list_id},{ts(created)},{q('perf peer list ' + str(list_id))},"
            f"{q(MOODS[index % len(MOODS)])},{q('perf-peer-list-' + str(list_id))},{ts(created)},{PEER_USER_ID},NULL)"
        )

    item_rows = []
    item_id = ITEM_START
    for index in range(SEED_LIST_COUNT):
        list_id = LIST_START + index
        created = now - timedelta(minutes=index * 11)
        for slot in range(5):
            restaurant_id = 1 + ((index + slot) % 43)
            item_rows.append(
                f"({item_id},{ts(created)},{q('perf memo ' + str(item_id))},{slot + 1},{restaurant_id},{list_id})"
            )
            item_id += 1
    for index in range(PRIMARY_LIST_COUNT):
        list_id = PRIMARY_LIST_START + index
        created = now - timedelta(days=3)
        for slot in range(20):
            restaurant_id = 1 + ((index + slot) % 43)
            item_rows.append(
                f"({item_id},{ts(created)},{q('perf memo ' + str(item_id))},{slot + 1},{restaurant_id},{list_id})"
            )
            item_id += 1
    for index in range(PEER_LIST_COUNT):
        list_id = PEER_LIST_START + index
        created = now - timedelta(days=5)
        for slot in range(5):
            restaurant_id = 1 + ((index + slot) % 43)
            item_rows.append(
                f"({item_id},{ts(created)},{q('perf memo ' + str(item_id))},{slot + 1},{restaurant_id},{list_id})"
            )
            item_id += 1

    follow_rows = []
    follow_id = FOLLOW_START
    seen_pairs = set()
    for index in range(SEED_USER_COUNT):
        follower_id = SEED_USER_START + index
        for slot in range(25):
            following_id = SEED_USER_START + ((index + 1 + slot * 13) % SEED_USER_COUNT)
            pair = (follower_id, following_id)
            if follower_id == following_id or pair in seen_pairs:
                continue
            seen_pairs.add(pair)
            created = now - timedelta(days=30 - slot)
            follow_rows.append(f"({follow_id},{ts(created)},{following_id},{follower_id})")
            follow_id += 1
        if follow_id - FOLLOW_START >= FOLLOW_COUNT:
            break
    assert follow_id - FOLLOW_START == FOLLOW_COUNT, follow_id - FOLLOW_START
    for slot in range(25):
        following_id = SEED_USER_START + slot
        created = now - timedelta(days=20 - slot)
        follow_rows.append(f"({follow_id},{ts(created)},{following_id},{PRIMARY_USER_ID})")
        follow_id += 1

    notification_rows = []
    for index in range(NOTIFICATION_COUNT):
        notification_id = NOTIFICATION_START + index
        receiver_id = SEED_USER_START + (index % SEED_USER_COUNT)
        actor_id = SEED_USER_START + ((index + 7) % SEED_USER_COUNT)
        feed_id = FEED_START + (index % FEED_COUNT)
        created = now - timedelta(minutes=index * 3)
        is_read = 1 if index % 3 == 0 else 0
        notification_rows.append(
            f"({notification_id},{ts(created)},{is_read},{q('perf notification ' + str(notification_id))},"
            f"'FEED_LIKE',{actor_id},{feed_id},{receiver_id},NULL)"
        )
    next_notification = NOTIFICATION_START + NOTIFICATION_COUNT
    for index in range(100):
        notification_id = next_notification + index
        created = now - timedelta(minutes=index * 5)
        is_read = 1 if index >= 20 else 0
        notification_rows.append(
            f"({notification_id},{ts(created)},{is_read},{q('perf primary notification')},"
            f"'FEED_LIKE',{SEED_USER_START + (index % SEED_USER_COUNT)},{FEED_START + index},{PRIMARY_USER_ID},NULL)"
        )

    saved_rows = []
    saved_id = SAVED_START
    seen_saved = set()
    for index in range(SEED_USER_COUNT):
        user_id = SEED_USER_START + index
        for slot in range(5):
            list_index = (index * 3 + slot * 17) % SEED_LIST_COUNT
            list_id = LIST_START + list_index
            pair = (user_id, list_id)
            if list_id == LIST_START + index or pair in seen_saved:
                continue
            seen_saved.add(pair)
            created = now - timedelta(days=14 - slot)
            saved_rows.append(f"({saved_id},{ts(created)},{list_id},{user_id})")
            saved_id += 1
            if saved_id - SAVED_START >= SAVED_COUNT:
                break
        if saved_id - SAVED_START >= SAVED_COUNT:
            break
    assert saved_id - SAVED_START == SAVED_COUNT, saved_id - SAVED_START
    for index in range(PRIMARY_LIST_COUNT):
        list_id = LIST_START + (index * 9) % SEED_LIST_COUNT
        saved_rows.append(f"({saved_id},{ts(now - timedelta(days=index))},{list_id},{PRIMARY_USER_ID})")
        saved_id += 1
    for index in range(PEER_LIST_COUNT):
        list_id = LIST_START + (index * 11) % SEED_LIST_COUNT
        saved_rows.append(f"({saved_id},{ts(now - timedelta(days=index))},{list_id},{PEER_USER_ID})")
        saved_id += 1

    return users, restaurants, feed_rows, like_rows, comment_rows, list_rows, item_rows, follow_rows, notification_rows, saved_rows


def emit_cleanup():
    print("DELETE FROM `saved_restaurant_list` WHERE `id` >= %d;" % SAVED_START)
    print("DELETE FROM `notification` WHERE `id` >= %d;" % NOTIFICATION_START)
    print("DELETE FROM `follow` WHERE `id` >= %d;" % FOLLOW_START)
    print("DELETE FROM `restaurant_list_item` WHERE `id` >= %d;" % ITEM_START)
    print("DELETE FROM `restaurant_list` WHERE `id` >= %d;" % LIST_START)
    print("DELETE FROM `feed_comment` WHERE `id` >= %d;" % COMMENT_START)
    print("DELETE FROM `feed_like` WHERE `id` >= %d;" % LIKE_START)
    print("DELETE FROM `feeds` WHERE `id` >= %d;" % FEED_START)
    print("DELETE FROM `restaurant` WHERE `id` >= %d;" % RESTAURANT_VARIANT_START)
    print("DELETE FROM `users` WHERE `id` >= %d;" % SEED_USER_START)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cleanup", action="store_true", help="emit DELETE statements instead of inserts")
    parser.add_argument("--now", help="ISO-8601 base time (default: current KST time)")
    args = parser.parse_args()

    if args.cleanup:
        emit_cleanup()
        return

    now = datetime.now(KST) if not args.now else datetime.fromisoformat(args.now).astimezone(KST)
    users, restaurants, feeds, likes, comments, lists, items, follows, notifications, saved = build_rows(now)

    print("SET NAMES utf8mb4;")
    print("SET SESSION sql_mode='NO_AUTO_VALUE_ON_ZERO';")
    insert("users", ("id", "created_at", "email", "kakao_id", "login_id", "nickname", "password", "profile_image", "provider", "role"), users)
    insert("restaurant", ("id", "created_at", "address", "category", "kakao_place_id", "lat", "lng", "name", "phone", "region1", "region2", "region3", "region4", "road_address"), restaurants)
    insert("feeds", ("id", "created_at", "content", "image_url", "like_count", "mood_tag", "updated_at", "restaurant_id", "user_id", "deleted_at"), feeds)
    insert("feed_like", ("id", "created_at", "feed_id", "user_id"), likes)
    insert("feed_comment", ("id", "created_at", "content", "feed_id", "user_id", "deleted_at"), comments)
    insert("restaurant_list", ("id", "created_at", "description", "mood_tag", "title", "updated_at", "user_id", "deleted_at"), lists)
    insert("restaurant_list_item", ("id", "created_at", "memo", "order_index", "restaurant_id", "list_id"), items)
    insert("follow", ("id", "created_at", "following_id", "follower_id"), follows)
    insert("notification", ("id", "created_at", "is_read", "message", "type", "actor_id", "feed_id", "receiver_id", "restaurant_list_id"), notifications)
    insert("saved_restaurant_list", ("id", "created_at", "restaurant_list_id", "user_id"), saved)
    print("ANALYZE TABLE users, restaurant, feeds, feed_like, feed_comment, restaurant_list, restaurant_list_item, follow, notification, saved_restaurant_list;")


if __name__ == "__main__":
    main()
