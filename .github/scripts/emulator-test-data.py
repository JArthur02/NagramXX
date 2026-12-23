#!/usr/bin/env python3
"""Test data for emulator-offline.sh, in the app's own format.

  emulator-test-data.py profile > userconfing.xml   a dummy signed-in profile
  emulator-test-data.py premium > userconfing.xml   the same profile with Telegram Premium
  emulator-test-data.py chats cache4.db             two contacts, a group, a channel and messages

Constructors change with the API layer, so they are read from the source. If the fields of one
of these types change, adapt the function that writes it to readParams() of the class in TLRPC.java.
"""
import base64
import re
import sqlite3
import struct
import sys
import time

SOURCE = 'TMessagesProj/src/main/java/org/telegram/tgnet/TLRPC.java'
TLRPC = open(SOURCE, encoding='utf-8').read()
NOW = int(time.time())
ME, ALICE, BOB, GROUP, CHANNEL = 5000000001, 5000000002, 5000000003, 2000000001, 2000000002


def constructor(name):
    m = re.search(r'class %s extends \w+[^{]*\{[^{}]{0,200}?constructor = (0x[0-9A-Fa-f]+)' % name, TLRPC)
    if not m:
        sys.exit('%s is not in %s any more' % (name, SOURCE))
    return struct.pack('<I', int(m[1], 16))


def int32(v):
    return struct.pack('<I', v & 0xffffffff)


def int64(v):
    return struct.pack('<q', v)


def string(text):
    b = text.encode()
    b = (bytes([len(b)]) if len(b) < 254 else b'\xfe' + struct.pack('<I', len(b))[:3]) + b
    return b + b'\0' * (-len(b) % 4)


def vector(items):
    return int32(0x1cb5c415) + int32(len(items)) + b''.join(items)


def fields(*values):
    """Flags and fields: each value is (flag bit, serialized field) or (flag bit, True or False)."""
    flags, data = 0, b''
    for bit, value in values:
        if value is not None and value is not False:
            flags |= 1 << bit
            data += b'' if value is True else value
    return flags, data


def user(uid, name, phone, me=False, premium=False):
    flags, data = fields((10, me), (11, not me), (12, not me), (28, premium), (0, int64(1)), (1, string(name)), (4, string(phone)))
    return constructor('TL_user') + int32(flags) + int32(0) + int64(uid) + data


def channel(cid, title, broadcast):
    flags, _ = fields((5, broadcast), (8, not broadcast), (0, not broadcast), (13, True), (17, True))
    return (constructor('TL_channel') + int32(flags) + int32(0) + int64(cid) + int64(1) + string(title)
            + constructor('TL_chatPhotoEmpty') + int32(NOW - 1000000) + int32(3))


def peer(did):
    return constructor('TL_peerUser') + int64(did) if did > 0 else constructor('TL_peerChannel') + int64(-did)


def entity(kind, text, part, extra=b''):
    utf16 = lambda s: len(s.encode('utf-16-le')) // 2
    return constructor(kind) + int32(utf16(text[:text.index(part)])) + int32(utf16(part)) + extra


def message(mid, did, sender, text, entities=None, reply=None, forward=None, contact=None, edited=False, views=None):
    date = NOW - 6000 + mid * 60
    if forward:
        forward = constructor('TL_messageFwdHeader') + int32(1) + peer(forward) + int32(date - 5000)
    if reply:
        reply = constructor('TL_messageReplyHeader') + int32(1 << 4) + int32(reply)
    if contact:
        contact = constructor('TL_messageMediaContact') + string(contact) + string('Bob') + string('') + string('') + int64(BOB)
    before, sender_data = fields((8, peer(sender) if sender else None))
    header, header_data = fields((2, forward), (3, reply))
    after, after_data = fields((9, contact), (7, vector(entities) if entities else None),
                               (10, int32(views) + int32(2) if views else None), (15, int32(date + 30) if edited else None))
    flags = before | header | after | (sender == ME) << 1 | (not sender) << 14
    return (constructor('TL_message') + int32(flags) + int32(0) + int32(mid) + sender_data + peer(did) + header_data
            + int32(date) + string(text) + after_data)


def write_profile(premium):
    print("<?xml version='1.0' encoding='utf-8' standalone='yes' ?>")
    print('<map><string name="user">%s</string><int name="selectedAccount" value="0" />'
          % base64.b64encode(user(ME, 'Nagram', '10000000001', me=True, premium=premium)).decode())
    print('<boolean name="syncContacts" value="false" /></map>')


def write_chats(path):
    styled = 'Hello! This has bold text, a code sample and a link: https://example.com'
    code = 'fun main() {\n    println("Hello")\n}'
    chats = {
        ALICE: [
            (ALICE, styled, dict(entities=[entity('TL_messageEntityBold', styled, 'bold text'),
                                           entity('TL_messageEntityCode', styled, 'code sample'),
                                           entity('TL_messageEntityUrl', styled, 'https://example.com')])),
            (ME, 'Hi Alice', dict(reply=1)),
            (ALICE, code, dict(entities=[entity('TL_messageEntityPre', code, code, string('kotlin'))])),
            (ME, 'A longer message, to see how text wraps in a bubble and where the time and the ticks end up.', dict(edited=True)),
            (ALICE, 'Forwarded from Bob', dict(forward=BOB)),
            (ALICE, '', dict(contact='10000000003')),
            (ALICE, 'See you tomorrow!', {}),
        ],
        -GROUP: [
            (ALICE, 'First message in the group', {}),
            (BOB, 'Second message, a reply', dict(reply=1)),
            (ME, 'My own message in the group', {}),
            (BOB, 'Last message in the group', {}),
        ],
        -CHANNEL: [
            (None, 'First post in the channel', dict(views=1234)),
            (None, 'Last post in the channel', dict(views=567)),
        ],
    }
    db = sqlite3.connect(path)
    for uid, name, phone in (ALICE, 'Alice', '10000000002'), (BOB, 'Bob', '10000000003'):
        db.execute('REPLACE INTO users(uid, name, status, data) VALUES(?, ?, 0, ?)', (uid, name.lower() + ';;;', user(uid, name, phone)))
        db.execute('REPLACE INTO contacts(uid, mutual) VALUES(?, 1)', (uid,))
    for cid, title, broadcast in (GROUP, 'Test group', False), (CHANNEL, 'Test channel', True):
        db.execute('REPLACE INTO chats(uid, name, data) VALUES(?, ?, ?)', (cid, title.lower(), channel(cid, title, broadcast)))
    for did, messages in chats.items():
        last = len(messages)
        for mid, (sender, text, extra) in enumerate(messages, 1):
            db.execute('REPLACE INTO messages_v2(mid, uid, read_state, send_state, date, data, out, ttl, media, imp, mention, '
                       'forwards, thread_reply_id, is_channel, reply_to_message_id, reply_to_story_id) '
                       'VALUES(?, ?, ?, 0, ?, ?, ?, 0, 0, 0, 0, 0, 0, ?, 0, 0)',
                       (mid, did, 2 if mid == last else 3, NOW - 6000 + mid * 60, message(mid, did, sender, text, **extra),
                        int(sender == ME), max(0, -did)))
        db.execute('REPLACE INTO dialogs(did, date, unread_count, last_mid, inbox_max, outbox_max, last_mid_i, unread_count_i, pts, '
                   'date_i, pinned, flags, folder_id, unread_reactions, ttl_period, unread_poll_votes) '
                   'VALUES(?, ?, 1, ?, ?, ?, 0, 0, ?, 0, 0, 0, 0, 0, 0, 0)',
                   (did, NOW - 6000 + last * 60, last, last - 1, last, 10 if did < 0 else 0))
    db.commit()
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)')
    db.close()


if sys.argv[1:] in (['profile'], ['premium']):
    write_profile(premium=sys.argv[1] == 'premium')
elif len(sys.argv) == 3 and sys.argv[1] == 'chats':
    write_chats(sys.argv[2])
else:
    sys.exit(__doc__)
