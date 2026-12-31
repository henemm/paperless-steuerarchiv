# Der Vermittler zu Claude, gebaut auf dem Server. Alles mit fester Fassung und Prüfsumme, nur für Rechner mit x86-64.
FROM python:3.14-slim@sha256:6d1ef73b35eb9aa9e2e268517bc82e2e8ec7a74dbac397b46c70b020331084d0
# Das unveränderte Programm vom Hersteller. Neue Fassung: Die Prüfsumme steht in manifest.json im selben Ordner.
ADD --chmod=755 --checksum=sha256:b4867406bbf4053e627d466a46dde08b509962e4f0cd240deefc08ed440617d5 \
    https://downloads.claude.ai/claude-code-releases/2.1.358/linux-x64/claude /usr/local/bin/claude
WORKDIR /app
COPY vermittler.py /app/
# Im Projektordner darf womöglich nur der Besitzer lesen.
RUN chmod 644 /app/*
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 HOME=/tmp
USER 1000:1000
ENTRYPOINT ["python", "/app/vermittler.py"]
