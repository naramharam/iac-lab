FROM python:3.14-alpine@sha256:9d944bbbe74e157fd2489f44c5217fdf29c5edde90a11f1a99626570ae0ce193
# 기본 이미지에 아직 반영되지 않은 보안 수정을 받는다
RUN apk upgrade --no-cache
COPY app.py /app.py
ARG VERSION=dev
ENV VERSION=$VERSION
USER 65534
CMD ["python", "/app.py"]
