# Ein Abbild für die Anmeldung und die beiden MCP-Server, gebaut auf dem Server. Alles mit fester Fassung und Prüfsumme.
FROM python:3.14-slim@sha256:6d1ef73b35eb9aa9e2e268517bc82e2e8ec7a74dbac397b46c70b020331084d0
WORKDIR /app
COPY pakete.txt /app/
# Ohne pip kann später niemand etwas nachladen.
RUN pip install --no-cache-dir --disable-pip-version-check --root-user-action=ignore --require-hashes --only-binary :all: -r /app/pakete.txt \
    && rm -rf /usr/local/lib/python3.14/site-packages/pip* /usr/local/lib/python3.14/ensurepip /usr/local/bin/pip*
# Im Projektordner darf womöglich nur der Besitzer lesen.
COPY starten.py anmeldung.py umsaetze.py /app/
RUN chmod 644 /app/*
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
USER 1000:1000
ENTRYPOINT ["python", "/app/starten.py"]
