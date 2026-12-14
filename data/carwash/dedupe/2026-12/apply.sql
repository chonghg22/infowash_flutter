-- 중복 정리 dedupe-2026-12-tier1: 171쌍 병합 (pipeline.carwash prep-dedupe --tier1 생성). 운영 적용은 오너 승인 후.
-- 선행: supabase/migrations/20261202000000_carwash_merge_fix.sql. 되돌리기: 같은 폴더 rollback.sql
begin;

-- 0) 직전 백업(같은 트랜잭션). 이미 있으면 여기서 실패 → 두 번 적용 방지
create schema if not exists infowash_backup;
revoke all on schema infowash_backup from public, anon, authenticated;
create table infowash_backup.car_wash_dedupe_2026_12_tier1 as select * from infowash.car_wash;
create table infowash_backup.review_dedupe_2026_12_tier1 as select * from infowash.review;
create table infowash_backup.favorite_dedupe_2026_12_tier1 as select * from infowash.favorite;
create table infowash_backup.report_dedupe_2026_12_tier1 as select * from infowash.report;

-- 1) 대상 확인: 171쌍 모두 양쪽 ACTIVE 여야 함
create temp table _dedupe_pairs (keep_id uuid, drop_id uuid, seq int) on commit drop;
insert into _dedupe_pairs values
  ('e64a8f7a-c8f6-48d2-8138-86db170f82c1'::uuid, 'd8f5ac38-63a5-4fd9-a4be-917a5d54c33d'::uuid, 1),
  ('f5d5f034-a078-49bc-8af3-7ef6eca163ac'::uuid, '0c416604-5064-4cdd-9a0b-4a26c9e97fd3'::uuid, 2),
  ('00c106bd-4364-4ce2-9a6a-9b4aa0b5a065'::uuid, '67dfcc83-e18e-4cd6-b2cd-d208eee002e6'::uuid, 3),
  ('b1d7a761-c631-4a31-ac53-6520ce085dc2'::uuid, '014adf5e-8106-4423-927a-9ee9d9a8c3e7'::uuid, 4),
  ('de4d131a-edc2-483e-b1e4-2c495e506372'::uuid, '024fd0f4-aa83-4344-9a57-e98b190cbe35'::uuid, 5),
  ('82476a76-a5f8-4385-a1b3-5733a69f6e7b'::uuid, '0eb85587-c993-4f26-9c44-ca026d7e3903'::uuid, 6),
  ('3bf3d3da-2deb-4a69-b7c1-6efed1b5dafb'::uuid, '0f14c415-ed3d-47cc-a688-408bf424ac05'::uuid, 7),
  ('9360f01b-3089-4b22-878a-f8317a7347cd'::uuid, '141467a2-a4a7-4f69-bb60-8c34ed06762f'::uuid, 8),
  ('156a439a-5bd4-43ff-a555-98b675ad3475'::uuid, '14ae97ac-ad11-4f52-ba1b-0fc626c02559'::uuid, 9),
  ('16604c17-88f1-47af-9bf5-9a1b644b1ad5'::uuid, '21e536bc-d39f-4895-b7b4-91f27a7a0cbd'::uuid, 10),
  ('f28cf07f-6642-455d-b036-2f9c317ced5e'::uuid, '18ffb2fa-e09b-42c4-9414-81560b8d3820'::uuid, 11),
  ('42e4ac0a-556d-427f-9487-7c4415f236fa'::uuid, '1a10e798-17b9-4523-8c28-e956d23114f7'::uuid, 12),
  ('d937c446-0f1a-4f8a-a0b1-03b389c2830b'::uuid, '233d7853-3c4f-4af6-b936-b059cbd48498'::uuid, 13),
  ('794fc131-95e6-46ba-9cea-69698e788cfa'::uuid, '25cb386f-7e4f-4854-984c-3603150c5908'::uuid, 14),
  ('436560bf-8142-4857-a2f4-0c581f8cd0b1'::uuid, '2896bb83-5087-4575-9cfd-4b29824706aa'::uuid, 15),
  ('8b55586c-1144-4d63-a4d5-1a65bdd51ea4'::uuid, '2af10be0-054a-4b23-af4e-ab57a2dcdea0'::uuid, 16),
  ('f4e25537-e78d-4f40-9c76-28f682b4f3b0'::uuid, '2c679133-e100-400c-96f6-50463591b8d4'::uuid, 17),
  ('f3f39980-9a59-4b55-8c01-29b1987174eb'::uuid, '32cca994-6f60-44ea-b851-cef6e0705fac'::uuid, 18),
  ('96170ae3-195e-4e56-ba48-8459f92af114'::uuid, '38474b5b-43da-4b2c-b446-faabc86dc4af'::uuid, 19),
  ('b099d567-5e92-41ee-b9fc-dd8b158ba93e'::uuid, '3ae12f8f-abc7-48a1-897d-45f184f6f3f3'::uuid, 20),
  ('8aaf7f6f-8786-4b9b-b70b-113842bc6128'::uuid, '3c47b03c-4905-46bc-bf45-5e5278b8a384'::uuid, 21),
  ('c916a169-73a0-482f-b201-55d27a47dbd5'::uuid, '411c6372-e888-44c2-b191-5f31ef546c7a'::uuid, 22),
  ('936b926f-02e2-492c-afa1-f59fe15f6c52'::uuid, '4275c2c5-6683-499b-85b0-6ae0baa87608'::uuid, 23),
  ('bd0460ef-79d3-48e8-812c-b02cf314467e'::uuid, '45c5d6e3-9189-4b4a-a5f4-db2535d5f0bd'::uuid, 24),
  ('f13ca8e1-4b76-4bd0-8d59-5a5fb4874538'::uuid, '45f25f43-ac08-4112-88ef-2ac653c12fa3'::uuid, 25),
  ('7c32134c-226c-4018-b754-a29a44509007'::uuid, '47650c63-06cd-4903-9232-2fc11eb4c5a0'::uuid, 26),
  ('8b799e5b-8289-4200-834b-f9e5aade0cca'::uuid, '4a596958-3b07-4ce9-baae-1b0ea7f1fec8'::uuid, 27),
  ('a7c32303-5e31-4261-b57b-8902ea1e3afe'::uuid, '4ef2651d-b343-4448-8750-5ca624379ebc'::uuid, 28),
  ('9613d023-23bc-4579-b8e0-17cf96b86a3d'::uuid, '52257586-18e5-419a-9a84-0465d37dd42a'::uuid, 29),
  ('ab1ca59a-b81e-4b09-a307-b5fe0ecd18ba'::uuid, '5826f8e0-0cda-4e82-806c-34339b5ab140'::uuid, 30),
  ('ece81b46-0ced-4111-8f50-77bba5cf7a8e'::uuid, '5a51e4ad-7ed1-4815-a6b2-a41238829eb6'::uuid, 31),
  ('5bed47f9-1282-4488-8dce-934b3e3aa0a6'::uuid, 'aaa7bcc7-988c-4333-ac99-bd4c5fb061e7'::uuid, 32),
  ('6a2588b1-6478-42cf-8d2c-f8d19329c123'::uuid, '625bb7e8-e6bb-425d-9d4e-3cab412b541a'::uuid, 33),
  ('9c200608-d8bf-4f40-80d6-0677773dd8c5'::uuid, '8a574c80-9975-43f7-bd3d-9190addf5b18'::uuid, 34),
  ('e1df644f-0116-47ee-9712-e50db531551c'::uuid, '948494b9-6977-4b5e-80c0-a477e002d69a'::uuid, 35),
  ('a5a92c06-6173-46bf-8bf2-67e336b6ac3e'::uuid, '9812394a-6506-488c-998b-40bd55cf248a'::uuid, 36),
  ('f6ae386b-bf10-452a-a599-d988aadb2e51'::uuid, '9969f25b-ea07-4c27-8d3e-f5f2bbb3f113'::uuid, 37),
  ('cc3f3d60-8dd0-4a44-9e0a-1c5e59df0ab9'::uuid, '9b448d90-d178-4fa7-872e-ba3fbe42b9fa'::uuid, 38),
  ('f59f81f6-6f71-48e5-944b-27acf05e4f38'::uuid, '9d081cd4-5949-4173-a7f6-bea4f4c33cf1'::uuid, 39),
  ('bdfda76f-b2b5-42ee-ab42-9564d061cb5d'::uuid, '9d9c424d-084d-45ed-b4cc-83c8991370e3'::uuid, 40),
  ('c7dfc681-b6de-4cfa-a00e-8faf4c27aed6'::uuid, 'a4150812-2219-44d6-8142-ee8258297b6e'::uuid, 41),
  ('ce2bce25-9a08-4ff8-8865-3e9c9b552885'::uuid, 'a9f768f2-3da3-4958-87dd-9811e57f3f77'::uuid, 42),
  ('ae89bd7f-0bf4-4ae0-98b0-9ba813b3f55b'::uuid, 'ae31445d-1390-456c-8a4d-a3045378fa0d'::uuid, 43),
  ('ed8599c9-5c25-4b03-bee0-bc7f5756add9'::uuid, 'bbc77f6e-584c-48fa-8031-18daa28934d7'::uuid, 44),
  ('cbfe3d4c-5c61-4099-a945-4ac2d737dac7'::uuid, 'da800c7e-9af4-4884-9328-d9b8246b1502'::uuid, 45),
  ('f9a81d02-b138-464a-8745-f699ddc0aa37'::uuid, 'd3d7fd4f-134a-4724-89d8-fd9f29cfbf5b'::uuid, 46),
  ('fba62b28-e8f4-4e05-971b-a8b0259b3955'::uuid, 'd565d38f-77d2-43e6-ba57-4f90a44ac4ea'::uuid, 47),
  ('eb347d42-9b3d-4755-a003-2721ba910199'::uuid, 'dbe76b61-5c32-4fcd-af8f-df28b74009b0'::uuid, 48),
  ('f5e37ce8-7876-4501-91f1-10e07d31728a'::uuid, 'e5d9afaf-a397-41ca-9918-0383239a7a54'::uuid, 49),
  ('1f691b14-be0a-4602-bbd1-635c869cb6ba'::uuid, 'c9816fda-1cb8-4a61-a64b-ba413a894419'::uuid, 50),
  ('5246f85f-1c7f-4071-971d-8a8953f60354'::uuid, 'a28d5137-ba4b-4b42-a0d3-bf1b0e1d1884'::uuid, 51),
  ('ba37f7d6-32c4-4620-a7ab-23a94eacdd22'::uuid, 'fa568538-df7e-4e82-81ae-10b028c6e0e6'::uuid, 52),
  ('d322722a-2bd6-4f53-9d76-b0ba012584e2'::uuid, '9744301a-489e-4337-80ec-fd140f5f35d8'::uuid, 53),
  ('9cead231-0db3-430f-84aa-41cf14dfff35'::uuid, '4e8fe7a7-919b-4dcd-8f21-91798289a7fd'::uuid, 54),
  ('4eb05c51-55df-4066-8f30-edd18d289e10'::uuid, '76871bb5-9fd7-4d98-a996-c83444150d5a'::uuid, 55),
  ('308ac6b6-67fe-466a-a932-7915b5a7b51a'::uuid, '7d53b95f-20f2-4e62-89db-e7c5efaad2d2'::uuid, 56),
  ('4183031c-4384-4986-9ddf-2bf0344077c1'::uuid, 'dec2455e-32af-4ca0-b964-a7314b53b236'::uuid, 57),
  ('6813919e-dc90-45d1-bbae-42f4b1ef0f67'::uuid, 'a879e708-fb5b-4bb8-a7cc-97372806a413'::uuid, 58),
  ('1a984201-3ed0-4919-bbd1-6ebb2aea1f59'::uuid, '540ce442-3652-4a05-9ce4-8800fb403644'::uuid, 59),
  ('aa00b7fc-cbcc-4e21-b54c-970fad550366'::uuid, 'd351d5de-2828-4eda-a1f9-dc7c624e80c9'::uuid, 60),
  ('26fc610a-6474-4597-8a90-f2190c73676a'::uuid, '30464b56-4a32-4c16-ba99-9ddbbfeacf79'::uuid, 61),
  ('a08adbf1-5917-4f8b-b98f-f0b7e0564d4a'::uuid, '727009c6-b7fb-42c8-8748-2f05f7795b0a'::uuid, 62),
  ('eb6ad4b3-1bb0-46ac-937c-1c31e86df59c'::uuid, '3cd178ca-84da-4044-8177-dd73691a840a'::uuid, 63),
  ('38d8abb6-886f-4c7e-b58e-d1421d77e97d'::uuid, '637617d2-62ef-4a91-ac5b-8fe05e61743e'::uuid, 64),
  ('df5fafdf-ad00-4d81-b869-53424ab0f6ef'::uuid, '55fe89d2-98b0-49c3-aa35-015abbd4ab0b'::uuid, 65),
  ('64c3315a-ca45-454c-abca-a89a4ce3f17f'::uuid, '0ebd63ae-6e6f-4a1c-a767-d2c1210deb6c'::uuid, 66),
  ('4f9f0605-56a9-454a-8fe9-744ea973f98a'::uuid, '47db6c14-abcd-417b-a8ff-3c8761d406cc'::uuid, 67),
  ('0222f9c8-5297-4ad5-9081-656843eae35e'::uuid, '3a0c5fcf-f340-45ff-a134-9b8193220c63'::uuid, 68),
  ('fb17ff75-1a72-430c-b94d-5613cdf3a9a5'::uuid, 'd3896ea2-d5b5-47df-b6ec-1763962ec18d'::uuid, 69),
  ('41745771-3653-4f4d-8be0-5ec83ba82a9e'::uuid, 'ad7f5091-88ce-4438-907b-bb772a841e77'::uuid, 70),
  ('6117617c-422b-49ac-be85-7a45e7e8e8a8'::uuid, '5bc0f9a1-fcea-4b3e-a27e-53fa3f1ad7a8'::uuid, 71),
  ('cbfd1167-2ca6-4261-ad80-c4d7777426bd'::uuid, '3709e42b-2424-4fe6-8151-8416724f6874'::uuid, 72),
  ('296918cb-4070-415d-a915-d5095de8f087'::uuid, '603f3683-91d3-4ed4-bb7e-28b65f8033c1'::uuid, 73),
  ('8d52ab52-230c-4884-b45a-389f94fd55db'::uuid, '8fcafcb4-8dba-4a8e-94d8-32856938cd6d'::uuid, 74),
  ('ca9a80ae-516c-45ed-a662-572148ffe3cc'::uuid, '6201e01a-865b-4882-bbc9-0dcb22f3df03'::uuid, 75),
  ('c9eff408-1da1-4fee-a311-33baef35c70b'::uuid, 'c278120c-5996-4fea-9601-274f334afc0c'::uuid, 76),
  ('732771ab-0cc0-49bf-b4a5-f8609ce1f256'::uuid, '67e8dfc8-eb15-4fcb-961c-427fa351f94e'::uuid, 77),
  ('b3c95a50-2c8c-4144-8e50-98ac2c99a0ac'::uuid, '604b80fb-1b99-459b-82fb-fde6c0815471'::uuid, 78),
  ('8fc5964a-2d8d-4a0d-9bc1-74f15fdcf37d'::uuid, 'f45930b0-1a21-4be8-bfaf-b29bc89affea'::uuid, 79),
  ('f7ed40b8-c23e-495b-a356-181ad0c7a44b'::uuid, '547732af-448c-4419-ba56-b040861b3050'::uuid, 80),
  ('f06f3fbc-61e0-4fc6-a535-3fc53308b5f9'::uuid, '8cc06104-8213-4d28-9670-25f54d5391ea'::uuid, 81),
  ('4e94e92c-2552-477d-bb3a-d430fa60b3b9'::uuid, 'c006af7e-d6b8-4109-ac78-67dcd30c1ffd'::uuid, 82),
  ('d77cfcec-3590-465a-836a-20d74e2a7e07'::uuid, '062dd291-ed10-4219-928d-dbc53b202f52'::uuid, 83),
  ('5ff56cfd-4a58-4826-911d-a9a175d7771c'::uuid, '264407b7-4c74-48c1-9555-eef67f46d724'::uuid, 84),
  ('5952bdcd-1b00-492c-a8d5-88e11eb1a4b2'::uuid, '847aa163-6745-44ae-82cb-7a04bedb5668'::uuid, 85),
  ('0f816d57-948e-460a-b726-150c669011e3'::uuid, '310dc104-5adb-4146-94cf-2343f8b5ad58'::uuid, 86),
  ('882042ee-6871-4b98-adcc-1c24c0574e84'::uuid, '4d6bdc2f-b762-4072-b8c4-dd48e78c4cd8'::uuid, 87),
  ('f585259f-ceea-4be4-ba86-7d75fc546e41'::uuid, '6ff1c9f0-6395-4236-a4d4-86b2b0c33b78'::uuid, 88),
  ('cf2740b2-58a3-4d0d-89fc-d0b7d93a5d6e'::uuid, '6a8ac797-1706-44be-a8a1-0e18a31d3d85'::uuid, 89),
  ('f7c4e4f4-3ada-4fa5-a6e5-2b124c7ae668'::uuid, 'a78593cb-3bd7-46c2-acfb-3028f9f91733'::uuid, 90),
  ('782786d0-61d5-462b-8a7d-f05a8e254d22'::uuid, 'b01d36f2-182d-41d4-a923-b06a43ebf21d'::uuid, 91),
  ('1e13fdff-a396-4552-8a1d-ed64439abdfb'::uuid, '639d72a4-b37b-4c04-83c6-8ac9c776a052'::uuid, 92),
  ('be62854d-c245-4b88-9211-f45714d830df'::uuid, '359fb9d1-4a25-43a0-92dc-5f37fc36dbfc'::uuid, 93),
  ('39ae801e-015c-4ba5-9ca2-7d5ac6a3a740'::uuid, '3d415b7b-3eb2-4aab-ab0e-e3fa1e71056f'::uuid, 94),
  ('952d3a77-8ae7-4adc-951f-274ec8291080'::uuid, 'acab16fa-4bc0-4e77-a2a4-1fde24c9aca4'::uuid, 95),
  ('a83b8679-3d9b-4450-b279-ffde6dc84bec'::uuid, '28fdbe7d-94a7-44b3-9f44-c151f2cea399'::uuid, 96),
  ('4d820c22-8657-46f0-b1da-4a143c2b751d'::uuid, '90665dd9-fb1c-41a9-944e-d3db75fc9df1'::uuid, 97),
  ('f1730532-0523-4943-ab62-407293335a40'::uuid, '5636db8e-2d15-41cd-aa09-5e5807a9410b'::uuid, 98),
  ('035bcb07-5513-4067-9ecb-a94802147c4a'::uuid, '7533e7c5-2c8c-47ad-92f0-e38e34d56e92'::uuid, 99),
  ('8e0607c0-f2c0-434f-8429-4868d72dcf59'::uuid, '50b18261-6f8d-4cc3-b167-be11c0ab1cc7'::uuid, 100),
  ('11edfe1c-96bf-4269-a6af-0a471b8c967e'::uuid, '1f81dc7d-e686-423f-bf34-af14b7e3c5c8'::uuid, 101),
  ('90f4c471-1c08-4486-9f26-1ad577282a1a'::uuid, '3c632720-a223-4852-8cdc-de0610525bf2'::uuid, 102),
  ('4c401699-6c4f-4e7f-89d6-8e65919f16ef'::uuid, 'f1b2cfce-f6d1-4d64-97b2-3a770b7aa514'::uuid, 103),
  ('05fee768-5d09-40a3-92f6-1070ea031641'::uuid, 'a51ec755-bf1e-436c-a845-5c10d447e39f'::uuid, 104),
  ('5cca83fe-6c3f-443d-bea7-aa5d1ea5bba3'::uuid, '63c919ff-ea1c-4c18-a739-b7bf9cd544ce'::uuid, 105),
  ('020e4b13-c4a3-454c-9746-3779e0b9c2fb'::uuid, '607353b4-08bb-41f4-9214-7f1e68513dad'::uuid, 106),
  ('e43ea808-ca36-4794-a413-660a552e97bc'::uuid, '2cd84b5f-8b51-45f5-9371-497a794de733'::uuid, 107),
  ('14142ee5-125b-453b-9fea-eebd75e809df'::uuid, '05f352f3-c273-4b87-ac0a-0576d902b97a'::uuid, 108),
  ('dbe12378-4b9a-420b-9b6e-72cd53ea691c'::uuid, '8dfb3275-e510-4ff4-950b-0fa9f2a94276'::uuid, 109),
  ('5c8b3403-ce06-45de-9a38-453babcd1fd3'::uuid, 'db460800-4f56-4459-99f5-c828368c3c43'::uuid, 110),
  ('4921146c-2668-4048-a778-5c60d3bdb348'::uuid, 'c3ec88ff-2d0f-41ee-8d89-5eb6b67a0770'::uuid, 111),
  ('1359df25-60b6-4fa8-86dc-b42967d7ccb4'::uuid, '8b8af904-c43c-498a-aa8d-cf9c545516ad'::uuid, 112),
  ('ed6503bc-5cde-4e66-a6ee-bf101971612e'::uuid, 'aa08e65f-e02a-4b4c-8b62-c00514cbe1f3'::uuid, 113),
  ('b42c64da-be93-4e7d-be06-ee724276d8b2'::uuid, '8a056c2c-bb80-49de-b1ad-9e03fd012ea6'::uuid, 114),
  ('0c3fe0ce-106f-464a-a262-d8722b47a2b4'::uuid, '76a96097-1acb-4434-b72b-61fb73d4d00f'::uuid, 115),
  ('f0f91461-955b-42dc-be19-a186ff969398'::uuid, '95269644-3414-48e3-8ecb-e6398bdc98f8'::uuid, 116),
  ('3071d037-fe63-4180-b38d-52e7e45eed71'::uuid, '989bd879-57c8-4743-b411-937bd095aef9'::uuid, 117),
  ('cfe93de8-2039-4508-8fe7-9f7e7fbf18b8'::uuid, 'b35349a4-a2e7-419c-8b80-b31d3e84d806'::uuid, 118),
  ('91c4f447-4f25-4f9c-86d8-952028d38ca5'::uuid, '4d5e592b-ba6f-4783-a108-75e08de901ec'::uuid, 119),
  ('b2eefede-63e8-4005-93a9-2f7dfd398354'::uuid, 'ce307881-11de-43d3-aacc-0493199aaaaa'::uuid, 120),
  ('324e43f7-a76c-49e6-bd4e-521a7aa08811'::uuid, 'bc41935a-85f4-49ce-add9-74ce63f847af'::uuid, 121),
  ('41358647-c056-4fec-a127-45885d80fad7'::uuid, '6e12ae96-bd60-437e-8eb6-ecc82617d7ed'::uuid, 122),
  ('4d026685-e62f-4ca3-be77-4e60d19908ba'::uuid, '63f49251-8506-44fd-8225-63d48538f899'::uuid, 123),
  ('6a75241a-0eec-4757-9294-4d3099b7b3d5'::uuid, '9e2806ab-8830-48ed-a512-f595087ad188'::uuid, 124),
  ('5ee31cfc-68e4-4c29-b0de-6cdba1d8a5f7'::uuid, '9139f149-1ce9-4008-85a5-2547160d8138'::uuid, 125),
  ('b3cadd6b-d111-411e-93df-c029cd1609fe'::uuid, 'bfa8935e-5ea3-48c8-9e07-fad408e68f46'::uuid, 126),
  ('581ef1ac-e521-4428-82eb-2ee587d3c59e'::uuid, 'b0b0a57a-66df-4c5f-b8e7-7753e703f0ce'::uuid, 127),
  ('f677876a-1790-4c64-bbad-14909d957280'::uuid, '32b13399-bc74-4f28-ae58-8c414fa76ad4'::uuid, 128),
  ('b560df7c-8896-4377-be01-e80cc77222b4'::uuid, '785d9dbc-affb-4545-9ba3-0c283fa3f92d'::uuid, 129),
  ('edc66bd1-1894-43f1-9754-76b557c65b2f'::uuid, '728c0904-7dfa-4a53-893b-62e10ec01f4f'::uuid, 130),
  ('f96db32c-9299-418c-a80f-3bb854230528'::uuid, '22dafd1f-2a0b-4f13-a4bd-82b493ddd780'::uuid, 131),
  ('61325f31-eaca-4393-b9e1-eb770b1a04d1'::uuid, '9d74b393-aa0e-45ec-bc72-aaba56f98be8'::uuid, 132),
  ('6236b128-f5e9-4a7c-bf49-3a5a7c604199'::uuid, '154d3f27-7fd2-484c-a8bc-2fbf4f85573f'::uuid, 133),
  ('a66e77af-8a7a-4d6b-83dc-93717f49c671'::uuid, 'a5af9559-da51-4096-bfd1-adc67ca1e6b4'::uuid, 134),
  ('608f0634-d97a-40c0-abaa-5095e95000a9'::uuid, '8a4e5b21-c458-4e3a-b059-9d7f422d6f5f'::uuid, 135),
  ('d9a00695-3dc0-4fff-a566-db35df2eefa1'::uuid, '7f77902b-b3e5-46c3-8d62-e988f7a72c04'::uuid, 136),
  ('3db088cd-f5d3-4b1d-afe0-b866ab69bf13'::uuid, '19346dea-8d66-4d72-9de9-adfdc960742c'::uuid, 137),
  ('6f93c604-acec-4b7e-89ae-506dbdd251c9'::uuid, 'afba13c3-2749-4f03-b045-4e42389a08e7'::uuid, 138),
  ('f8d999cc-bb19-47e9-9b7f-5294f7426d56'::uuid, '6e5b93a9-daef-47f7-9459-2c84fe842610'::uuid, 139),
  ('5865c3ba-e5e4-4498-b32c-21ec5a245281'::uuid, '3bf11c10-5ae3-43a0-bd6b-8f91161d0b97'::uuid, 140),
  ('b4c07483-f903-4997-878f-19873cde7a46'::uuid, 'c1cc39ab-e1a3-4e5a-8ab1-5c5ef7005e5a'::uuid, 141),
  ('014bfebf-5f61-4fb5-bc13-08b5a80569d5'::uuid, 'd59a48e8-cbb9-48bc-b046-ecea19a1495c'::uuid, 142),
  ('214822de-da1b-4876-a8d7-76750c53d148'::uuid, '479decd0-3ff4-4838-82f7-261b23c441e2'::uuid, 143),
  ('13a93e3d-e59f-44a5-abc6-9b8b77cc4e48'::uuid, '711e090b-a986-4ae0-aebc-e38e6751285c'::uuid, 144),
  ('3529327a-3237-4c81-9d3c-c677c1f7be78'::uuid, '5254149b-68bf-4780-99c7-5bb164569bb9'::uuid, 145),
  ('c3162ff1-505c-4900-9110-a61f5862e835'::uuid, '992f0be2-a370-45f7-ace4-455d1dbacf8b'::uuid, 146),
  ('f5edf075-0197-41dc-a876-ad7b4c0c7fa5'::uuid, '39b79780-8504-4445-96a3-5462243a4958'::uuid, 147),
  ('8491e429-e3fd-47d7-9091-fbc62f926b80'::uuid, '52d0010a-9660-4517-9e26-8a1dd1b63ce8'::uuid, 148),
  ('3d0fd0fb-374b-4fd6-a403-e8120bba4c97'::uuid, 'c946eea7-4baf-4758-bda6-f04ee0f7f740'::uuid, 149),
  ('b8424803-76c7-4274-95cf-f0af037dfc07'::uuid, '03a0f8e6-75ce-43e8-ba2d-fb18574e97d2'::uuid, 150),
  ('3bf07811-d9ad-4c50-bb55-55697bf6fbd6'::uuid, 'c9f067aa-be38-4776-86e4-3fff4d11b09e'::uuid, 151),
  ('0690e357-e1b2-4bcc-a15d-0312b20c6dc2'::uuid, 'd428cd4b-47a9-426c-8cde-3906418dd568'::uuid, 152),
  ('97e7ce08-9e87-4f9d-a72c-ec5539a4a861'::uuid, 'cc7b834c-9185-42b6-8809-8627cb1ad43f'::uuid, 153),
  ('d7996087-ea84-4618-adc2-b8f9c370b2f3'::uuid, 'eaea7918-33e0-4b31-b8b2-3027e6e3d619'::uuid, 154),
  ('ec53191b-862e-4c3c-8f6b-62f1c035c65c'::uuid, 'b999be02-f655-478b-829a-72955552425e'::uuid, 155),
  ('5516fac6-6620-46be-b30c-18beed201e4a'::uuid, 'd6c1e229-1a1a-4797-a54f-57612d683214'::uuid, 156),
  ('341fb15b-0f39-458f-a9fd-d1d98a166d3f'::uuid, '6d26fe54-b631-4966-9ad1-28e3dc7d9d0f'::uuid, 157),
  ('a8cd7e9e-fe23-4bd8-ae82-ecc3dc4df74e'::uuid, '60f1191d-5680-42d9-8718-7862dc876b68'::uuid, 158),
  ('26959aa7-b3fd-4935-ad95-3e0a5a09a8fe'::uuid, 'c2980ed7-75f0-450f-b9c3-03a6eb258039'::uuid, 159),
  ('6ddd51f1-0766-4c4d-abb5-64f9cc0ebc6a'::uuid, 'a78e55f6-7883-4a8d-948d-8c63be278ca0'::uuid, 160),
  ('20143fa3-ae18-47ca-a05f-62c20dbac521'::uuid, 'a0cdbce3-e035-45ca-995a-47beb72d639e'::uuid, 161),
  ('310686ed-449a-4636-8f7c-424f14caeeeb'::uuid, 'b51a5b61-182a-4a0f-bfb4-ed676c3737fd'::uuid, 162),
  ('86884c06-4f6b-4921-b47b-48760977cddc'::uuid, 'e7eeb52b-1c27-4b2b-b000-f464764c8569'::uuid, 163),
  ('e6fab4c6-6899-4a07-85a6-d71eefd3f02d'::uuid, 'bd861fc4-8adf-4312-8820-a03e657bf0e5'::uuid, 164),
  ('cb65d1db-22af-43a5-a181-2f50f1195d59'::uuid, '837b8578-5789-499a-be54-1d311e647984'::uuid, 165),
  ('3625c17e-55f3-4718-9b90-838d14321dc0'::uuid, '8d1a3f52-8a9b-4f0d-bb90-c96fd8318492'::uuid, 166),
  ('1a68045a-c4dc-4d6e-b627-f3e0734cd4c4'::uuid, 'c170c9bc-7802-4fae-aafd-ade789c7ef2d'::uuid, 167),
  ('8e6c913a-3f67-45ac-8e91-c12e2d47358a'::uuid, '0b1660b4-c2ba-4de9-9dd5-4e884cb6e632'::uuid, 168),
  ('06cd0ab9-8cb1-43f7-8c75-087a9a3f1b16'::uuid, '1b7b215e-fd80-4b7d-bc8e-8908b3aa8889'::uuid, 169),
  ('0b8d72e2-7f9b-46a5-8e84-a689ecd02986'::uuid, 'b0273837-f524-4272-b852-8f9a1d5da446'::uuid, 170),
  ('3f027a90-eb85-4711-9cca-8f288aa3a7a5'::uuid, 'de90043a-e59f-4888-ac95-09a2129cc6bf'::uuid, 171);
do $$
declare v int;
begin
  select count(*) into v from _dedupe_pairs p
    join infowash.car_wash k on k.id = p.keep_id and k.status = 'ACTIVE'
    join infowash.car_wash d on d.id = p.drop_id and d.status = 'ACTIVE';
  if v <> 171 then raise exception '양쪽 ACTIVE 인 쌍이 %/171 — DB 가 바뀜. prep-dedupe 를 다시 돌릴 것', v; end if;
end $$;

-- 2) 병합(하나라도 건너뛰면 전체 취소)
do $$
declare r record; v jsonb;
begin
  for r in select * from _dedupe_pairs order by seq loop
    v := infowash.merge_car_wash(r.keep_id, r.drop_id, 'dedupe-2026-12-tier1');
    if not coalesce((v ->> 'merged')::boolean, false) then
      raise exception 'seq % 병합 안 됨: %', r.seq, v;
    end if;
  end loop;
end $$;

-- 3) 확인
do $$
declare v int;
begin
  select count(*) into v from infowash.car_wash_merge_log where batch = 'dedupe-2026-12-tier1' and unmerged_at is null;
  if v <> 171 then raise exception '병합 기록 %/171', v; end if;
  select count(*) into v from infowash.car_wash c join _dedupe_pairs p on p.drop_id = c.id
   where c.status = 'MERGED' and c.merged_into = p.keep_id;
  if v <> 171 then raise exception 'MERGED %/171', v; end if;
end $$;
select jsonb_build_object(
  'merged', (select count(*) from infowash.car_wash_merge_log where batch = 'dedupe-2026-12-tier1'),
  'reviews', (select coalesce(sum(cardinality(review_ids)), 0) from infowash.car_wash_merge_log where batch = 'dedupe-2026-12-tier1'),
  'favorites', (select coalesce(sum(cardinality(favorite_ids)), 0) from infowash.car_wash_merge_log where batch = 'dedupe-2026-12-tier1'),
  'reports', (select coalesce(sum(cardinality(report_ids)), 0) from infowash.car_wash_merge_log where batch = 'dedupe-2026-12-tier1'),
  'active', (select count(*) from infowash.car_wash where status = 'ACTIVE')) as result;

commit;
