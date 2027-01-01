# Die Bankverbindung, gebaut auf dem Server. Nur Python und openssl aus dem Grundabbild, nichts wird nachgeladen.
FROM python:3.14-slim@sha256:6d1ef73b35eb9aa9e2e268517bc82e2e8ec7a74dbac397b46c70b020331084d0
WORKDIR /app
COPY *.py /app/
# Im Projektordner darf womöglich nur der Besitzer lesen.
RUN chmod 644 /app/* && openssl version
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 HOME=/tmp
USER 1000:1000
ENTRYPOINT ["python", "/app/seite.py"]
