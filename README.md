# tapis-de-course

Pilote de séance de fractionné (20 min) pour le tapis Domyos T900D.

Ouvrir dans Chrome sur Android : https://outils-lab.github.io/tapis-de-course/

La page se connecte au tapis en Bluetooth (protocole FTMS) et règle elle-même
vitesse et inclinaison à chaque segment. Sans connexion, elle fonctionne en mode
guidé (bips et consignes à l'écran). Garder la clé de sécurité accrochée.

## Objectif Tiziana 2027

`tiziana.html` : programme de 15 semaines (14 déc. 2026 → 28 mars 2027) pour Raphaël (benjamins)
et Nina (poussines), en vue du 1,5 km « À Bou(t) de souffle pour Tiziana ». Séances endurance,
fractionné et tests pilotés sur le tapis, allures recalculées après chaque test, ressenti,
graphique de progression, badges, export JSON. Données enregistrées dans le navigateur.

## Programme famille

`programme.html` : un programme imposé par personne (Romain, Barbara, Raphaël, Nina). La séance
suivante ne se débloque qu'après la précédente faite jusqu'au bout. Synchronisation entre
téléphones via un Google Sheets (code Apps Script fourni dans l'onglet Réglages).
`tiziana.html` redirige vers cette page.
