-- Audit es append-only: el usuario de aplicacion solo lee e inserta. Sin UPDATE ni DELETE.
GRANT SELECT, INSERT ON AUDIT_ENTRIES TO ${app_user};
