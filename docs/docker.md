# What does the Docker command do?

The command downloads the PostgreSQL 17 image if needed and starts a container named `acid-trip` in the background. It sets the PostgreSQL administrator password to `x`. This container is for practice, not production.

Docker prints a long string of letters and numbers when it creates the container. This is the container ID. You don't need to copy it: the workshop commands use the name `acid-trip` instead.

The `-v` option makes your existing `workshop` folder available inside the container as read-only, so PostgreSQL can use the exercise files. Docker calls this a **bind mount**.

Separately, the PostgreSQL image creates an anonymous Docker volume for the database files. That volume keeps the data when the container stops and starts. If you delete and recreate the container, Docker creates a new volume rather than automatically reusing the old one; the old volume may remain on your computer.

