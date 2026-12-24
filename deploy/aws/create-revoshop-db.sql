\prompt 'Password for the new revoshop user: ' revoshop_password
CREATE ROLE revoshop LOGIN PASSWORD :'revoshop_password';
GRANT revoshop TO CURRENT_USER;
CREATE DATABASE revoshop OWNER revoshop;
REVOKE CONNECT ON DATABASE revoshop FROM PUBLIC;
