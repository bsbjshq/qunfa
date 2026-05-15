#!/bin/bash

clear

echo "======================================"
echo " Telegram 消息群发机器人 一键部署"
echo " Ubuntu 22+ / Debian 12+"
echo "======================================"

apt update -y
apt upgrade -y

apt install -y \
python3 \
python3-pip \
git \
curl \
wget \
unzip \
screen \
sqlite3

pip3 install --upgrade pip

mkdir -p /root/bot
cd /root/bot

cat > requirements.txt << EOF
aiogram==3.7.0
aiosqlite==0.20.0
EOF

pip3 install -r requirements.txt

echo ""
echo "======================================"
echo "请输入你的 Telegram Bot Token"
echo "======================================"
read BOT_TOKEN

echo ""
echo "======================================"
echo "请输入你的 Telegram 用户ID"
echo "======================================"
read ADMIN_ID

cat > config.py << EOF
BOT_TOKEN = "$BOT_TOKEN"

SUPER_ADMINS = [$ADMIN_ID]
EOF

cat > database.py << 'EOF'
import aiosqlite

DB_NAME = "data.db"

async def init_db():
    async with aiosqlite.connect(DB_NAME) as db:

        await db.execute("""
        CREATE TABLE IF NOT EXISTS groups (
            group_id INTEGER PRIMARY KEY,
            title TEXT,
            group_type TEXT
        )
        """)

        await db.execute("""
        CREATE TABLE IF NOT EXISTS admins (
            user_id INTEGER PRIMARY KEY
        )
        """)

        await db.execute("""
        CREATE TABLE IF NOT EXISTS blacklist (
            group_id INTEGER PRIMARY KEY
        )
        """)

        await db.execute("""
        CREATE TABLE IF NOT EXISTS send_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            group_id INTEGER,
            status TEXT,
            send_time TIMESTAMP DEFAULT CURRENT_TIMESTAMP
        )
        """)

        await db.commit()
EOF

cat > main.py << 'EOF'
import asyncio
import random
import aiosqlite

from aiogram import Bot, Dispatcher
from aiogram.types import Message
from aiogram.exceptions import TelegramRetryAfter

from config import BOT_TOKEN, SUPER_ADMINS
from database import *

bot = Bot(BOT_TOKEN)
dp = Dispatcher()

GROUP_TYPES = {
    "设置为代收商户群": "代收商户",
    "设置为代付商户群": "代付商户",
    "设置为码商群": "码商群"
}

async def add_group(group_id, title, group_type):
    async with aiosqlite.connect(DB_NAME) as db:
        await db.execute(
            "REPLACE INTO groups(group_id,title,group_type) VALUES(?,?,?)",
            (group_id, title, group_type)
        )
        await db.commit()

async def remove_group(group_id):
    async with aiosqlite.connect(DB_NAME) as db:
        await db.execute(
            "DELETE FROM groups WHERE group_id=?",
            (group_id,)
        )
        await db.commit()

async def get_groups_by_type(group_type):
    async with aiosqlite.connect(DB_NAME) as db:
        cursor = await db.execute(
            "SELECT group_id FROM groups WHERE group_type=?",
            (group_type,)
        )
        rows = await cursor.fetchall()
        return [x[0] for x in rows]

async def is_admin(user_id):
    async with aiosqlite.connect(DB_NAME) as db:
        cursor = await db.execute(
            "SELECT user_id FROM admins WHERE user_id=?",
            (user_id,)
        )
        row = await cursor.fetchone()
        return bool(row)

async def check_admin(user_id):
    if user_id in SUPER_ADMINS:
        return True
    return await is_admin(user_id)

@dp.message()
async def all_handler(message: Message):

    text = message.text or ""

    # 添加操作员
    if text.startswith("设置为操作员"):

        if message.chat.type != "private":
            return

        if message.from_user.id not in SUPER_ADMINS:
            return

        usernames = text.replace("设置为操作员", "").strip().split()

        ok = []

        for username in usernames:

            username = username.replace("@", "")

            try:
                user = await bot.get_chat(username)

                async with aiosqlite.connect(DB_NAME) as db:
                    await db.execute(
                        "REPLACE INTO admins(user_id) VALUES(?)",
                        (user.id,)
                    )
                    await db.commit()

                ok.append("@" + username)

            except Exception as e:
                print(e)

        await message.reply(
            "操作员添加成功:\n" + "\n".join(ok)
        )

        return

    # 删除操作员
    if text.startswith("删除操作员"):

        if message.chat.type != "private":
            return

        if message.from_user.id not in SUPER_ADMINS:
            return

        usernames = text.replace("删除操作员", "").strip().split()

        deleted = []

        for username in usernames:

            username = username.replace("@", "")

            try:
                user = await bot.get_chat(username)

                async with aiosqlite.connect(DB_NAME) as db:
                    await db.execute(
                        "DELETE FROM admins WHERE user_id=?",
                        (user.id,)
                    )
                    await db.commit()

                deleted.append("@" + username)

            except Exception as e:
                print(e)

        await message.reply(
            "已删除操作员:\n" + "\n".join(deleted)
        )

        return

    # 设置群类型
    if text in GROUP_TYPES:

        if not await check_admin(message.from_user.id):
            await message.reply("你不是机器人操作员")
            return

        await add_group(
            message.chat.id,
            message.chat.title,
            GROUP_TYPES[text]
        )

        await message.reply(
            f"当前群已设置为：{GROUP_TYPES[text]}"
        )

        return

    # 群发命令
    if text not in [
        "群发代收商户",
        "群发代付商户",
        "群发码商"
    ]:
        return

    if not await check_admin(message.from_user.id):
        return

    if message.chat.type != "private":
        return

    if not message.reply_to_message:
        await message.reply("请回复要群发的消息")
        return

    group_map = {
        "群发代收商户": "代收商户",
        "群发代付商户": "代付商户",
        "群发码商": "码商群"
    }

    group_type = group_map[text]

    groups = await get_groups_by_type(group_type)

    success = 0
    fail = 0

    for group_id in groups:

        retry = 0

        while retry < 3:

            try:

                await bot.copy_message(
                    chat_id=group_id,
                    from_chat_id=message.chat.id,
                    message_id=message.reply_to_message.message_id
                )

                success += 1

                break

            except TelegramRetryAfter as e:

                await asyncio.sleep(e.retry_after + 5)

            except Exception as e:

                print(e)

                error_text = str(e).lower()

                if (
                    "chat not found" in error_text
                    or "kicked" in error_text
                    or "forbidden" in error_text
                ):
                    await remove_group(group_id)

                retry += 1

                await asyncio.sleep(5)

        if retry >= 3:
            fail += 1

        await asyncio.sleep(
            random.uniform(0.8, 1.8)
        )

    await message.reply(
        f"群发完成\n成功: {success}\n失败: {fail}"
    )

async def main():
    await init_db()
    await dp.start_polling(bot)

asyncio.run(main())
EOF

screen -dmS tg-bot python3 /root/bot/main.py

echo ""
echo "======================================"
echo " 机器人部署完成"
echo " screen 名称: tg-bot"
echo " 查看运行:"
echo " screen -r tg-bot"
echo "======================================"
