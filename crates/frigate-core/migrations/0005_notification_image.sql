-- Image d'une alerte, au choix par règle : scene | zoom | full | boxed | none.
ALTER TABLE notification_rules ADD COLUMN image TEXT NOT NULL DEFAULT 'scene';
UPDATE notification_rules SET image = 'none' WHERE show_image = 0;
ALTER TABLE notification_rules DROP COLUMN show_image;
-- Chemin de l'image affichée, que la mise à jour GenAI reprend ; vide : sans image.
ALTER TABLE notified ADD COLUMN image_path TEXT;
