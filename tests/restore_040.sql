\set ON_ERROR_STOP on
SELECT ok040((SELECT extversion='0.4.0' FROM pg_extension WHERE extname='pg_splitjson'));
SELECT splitjson.check_all(true);
SELECT ok040((SELECT count(*)>=4 FROM splitjson._compound_indexes));
SELECT ok040(NOT EXISTS(SELECT 1 FROM splitjson._runner_leases));
SELECT * FROM splitjson.update_rows('part_batch','[{"id":1,"operations":[{"op":"increment","path":["n"]}]}]');
SELECT ok040(plan040($q$SELECT id FROM plan_batch WHERE tenant COLLATE "C"='t1' AND (doc->>'n')::numeric>9900$q$)::text LIKE '%plan_batch_restore%');
SET ROLE batch_a;
SELECT ok040((SELECT count(*)=1000 FROM plan_batch));
SELECT * FROM splitjson.update_rows('secure_batch','[{"id":1,"operations":[{"op":"increment","path":["n"]}]}]');
RESET ROLE;
SELECT splitjson.create_compound_index('part_batch','part_after_restore','{"keys":[{"path":["state"],"kind":"text"},{"column":"id","order":"DESC"}]}');
SELECT splitjson.check_all(true);
SELECT '0.4.0 dump/restore compound registrations, RLS, batch APIs and revision initialization passed';
