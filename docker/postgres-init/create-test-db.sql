-- The postgres image creates api_db from POSTGRES_DB. pytest needs its own database.
CREATE DATABASE api_db_test;
