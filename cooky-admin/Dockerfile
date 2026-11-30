FROM node:20-slim

WORKDIR /app

# Install build tools in case prebuild-install times out downloading from GitHub
RUN apt-get update && apt-get install -y --no-install-recommends python3 make g++ \
    && rm -rf /var/lib/apt/lists/*

COPY package*.json ./
RUN npm ci --omit=dev --registry=https://registry.npmmirror.com

COPY . .

EXPOSE 8787
CMD ["node", "server.js"]
