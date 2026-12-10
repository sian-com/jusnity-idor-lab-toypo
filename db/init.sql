-- 学習・検証用のDB初期化スクリプト（ローカル学習用の固定認証情報だけを使う。ほかの環境へ流用しない）
-- すべて架空の見本データ（実在の人物・会員・サービスとは無関係）

CREATE ROLE lab_app WITH LOGIN PASSWORD 'lab_app_local_only'
    NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;

CREATE TABLE lab_members (
    member_id INTEGER PRIMARY KEY,
    phone VARCHAR(20) NOT NULL,
    full_name VARCHAR(64),
    full_name_kana VARCHAR(64),
    email VARCHAR(128),
    birth_date DATE,
    gender VARCHAR(16),
    address TEXT,
    status VARCHAR(16) NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'suspended'))
);

-- トークンは SHA-256 の値だけを保存する（平文は保存しない）
CREATE TABLE lab_sessions (
    token_sha256 CHAR(64) PRIMARY KEY,
    member_id INTEGER NOT NULL REFERENCES lab_members (member_id)
);

-- 架空の会員12件。member_id は演習で順に試しやすいよう 1 からの連番にしてある
-- 電話番号と member_id 以外は任意登録の想定（未登録は NULL）
-- member_id 12 は停止済み（suspended）のアカウント
INSERT INTO lab_members (member_id, phone, full_name, full_name_kana, email, birth_date, gender, address, status) VALUES
(1,  '090-0000-0001', '山田 太郎', 'ヤマダ タロウ', 'member01@example.com', '1984-04-12', '男性', '東京都サンプル区1-1-1', 'active'),
(2,  '090-0000-0002', '佐藤 花子', 'サトウ ハナコ', 'member02@example.com', '1990-08-23', '女性', '東京都サンプル区2-2-2', 'active'),
(3,  '090-0000-0003', '鈴木 一郎', 'スズキ イチロウ', 'member03@example.com', '1978-11-05', '男性', '東京都サンプル区3-3-3', 'active'),
(4,  '090-0000-0004', '高橋 美咲', 'タカハシ ミサキ', 'member04@example.com', '1995-02-19', '女性', '東京都サンプル区4-4-4', 'active'),
(5,  '090-0000-0005', '田中 健太', 'タナカ ケンタ', 'member05@example.com', '1987-06-30', '男性', '東京都サンプル区5-5-5', 'active'),
(6,  '090-0000-0006', '伊藤 裕子', 'イトウ ユウコ', NULL, NULL, NULL, NULL, 'active'),
(7,  '090-0000-0007', '渡辺 誠', 'ワタナベ マコト', 'member07@example.com', '1975-12-01', '男性', '東京都サンプル区7-7-7', 'active'),
(8,  '090-0000-0008', NULL, NULL, NULL, NULL, NULL, NULL, 'active'),
(9,  '090-0000-0009', '小林 翔', 'コバヤシ ショウ', 'member09@example.com', '1989-07-08', '回答しない', '東京都サンプル区9-9-9', 'active'),
(10, '090-0000-0010', '加藤 直美', 'カトウ ナオミ', 'member10@example.com', '1980-01-16', '女性', '東京都サンプル区10-10-10', 'active'),
(11, '090-0000-0011', '吉田 大輔', 'ヨシダ ダイスケ', 'member11@example.com', '1993-03-27', '男性', '東京都サンプル区11-11-11', 'active'),
(12, '090-0000-0012', '見本 停止', 'ミホン テイシ', 'member12@example.com', '1991-09-09', '回答しない', '東京都サンプル区12-12-12', 'suspended');

-- 演習で使う教材用の固定トークン（公開の見本。実在の認証情報ではない）
--   会員1  : labtok-m01-4f9a1c7e2b6d
--   会員2  : labtok-m02-8d3e5a0c9f17
--   会員3  : labtok-m03-b62c7d41e0a9
--   会員12 : labtok-m12-0e7b3f95c2d8（停止済みのアカウント）
INSERT INTO lab_sessions (token_sha256, member_id) VALUES
(encode(sha256(convert_to('labtok-m01-4f9a1c7e2b6d', 'UTF8')), 'hex'), 1),
(encode(sha256(convert_to('labtok-m02-8d3e5a0c9f17', 'UTF8')), 'hex'), 2),
(encode(sha256(convert_to('labtok-m03-b62c7d41e0a9', 'UTF8')), 'hex'), 3),
(encode(sha256(convert_to('labtok-m12-0e7b3f95c2d8', 'UTF8')), 'hex'), 12);

-- PUBLIC の既定権限を外し、アプリ用ロール lab_app には参照に必要な権限だけを付ける
REVOKE ALL ON DATABASE lab_members_db FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_members_db TO lab_app;

REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_app;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
GRANT SELECT ON lab_members, lab_sessions TO lab_app;
