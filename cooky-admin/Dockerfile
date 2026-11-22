FROM node:20-alpine

WORKDIR /app

# better-sqlite3 build deps fallback if needed
RUN apk add --no-cache python3 make g++

COPY package*.json ./
RUN npm ci --omit=dev

COPY . .

EXPOSE 8787
CMD ["node", "server.js"]

