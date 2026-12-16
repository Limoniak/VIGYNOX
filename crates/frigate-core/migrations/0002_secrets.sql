-- Secrets des serveurs (mot de passe, en-têtes, certificat client, cookies SSO),
-- chiffrés en AES-256-GCM. La clé vient du Keystore Android et n'est jamais en base.
CREATE TABLE server_secrets (
  server_id INTEGER PRIMARY KEY REFERENCES servers(id) ON DELETE CASCADE,
  nonce     BLOB NOT NULL,
  sealed    BLOB NOT NULL
);
