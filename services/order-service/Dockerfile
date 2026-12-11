FROM node:26-alpine

WORKDIR /app

RUN addgroup -S appgroup && adduser -S appuser -G appgroup

COPY package.json package-lock.json ./

RUN npm ci --omit=dev && npm cache clean --force

COPY --chown=appuser:appgroup index.js ./

USER appuser

ENV NODE_ENV=production
ENV PORT=3002

EXPOSE 3002

CMD ["node", "index.js"]
