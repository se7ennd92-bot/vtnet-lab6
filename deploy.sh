#!/usr/bin/env bash
# =============================================================================
# deploy.sh
# ---------
# Script tự động triển khai dịch vụ REST API trong môi trường Sandbox
# (phục vụ cả kiểm thử cục bộ và GitHub Actions Runner).
#
# Các bước thực thi:
# 1. Giải nén gói phát hành release/model_release.zip vào deployment/
# 2. Khởi chạy Uvicorn/FastAPI server trong nền
# 3. Polling kiểm tra trạng thái /health cho tới khi sẵn sàng
# 4. Chạy smoke.py thực hiện Smoke Test HTTP
# 5. Ghi nhận biên lai triển khai deployment/receipt.json
# 6. Dọn dẹp máy chủ và gọi pipeline.py verify để nghiệm thu
# =============================================================================

set -euo pipefail

PORT="${PORT:-8000}"
HOST="127.0.0.1"

if [ -x ".venv/Scripts/python.exe" ]; then
    PYTHON="./.venv/Scripts/python.exe"
elif command -v python.exe >/dev/null 2>&1; then
    PYTHON="python.exe"
elif command -v python >/dev/null 2>&1; then
    PYTHON="python"
elif command -v python3 >/dev/null 2>&1; then
    PYTHON="python3"
else
    echo "LỖI: Không tìm thấy Python."
    exit 1
fi

echo "=========================================================="
echo " [CD] Bắt đầu triển khai Sandbox & Kiểm thử Smoke Test HTTP"
echo "=========================================================="

# 1. Kiểm tra file phát hành
if [ ! -f "release/model_release.zip" ]; then
    echo "LỖI: Không tìm thấy gói phát hành release/model_release.zip! Hãy chạy 'python pipeline.py package' trước."
    exit 1
fi

# 2. Chuẩn bị thư mục triển khai deployment/
echo "[1/4] Chuẩn bị không gian Sandbox và giải nén tạo phẩm..."
rm -rf deployment
mkdir -p deployment reports
"$PYTHON" -c "import zipfile, sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" \
    release/model_release.zip deployment

# 3. Khởi động API server trong background
echo "[2/4] Khởi động REST API serving tại http://$HOST:$PORT..."
export MODEL_PATH="deployment/model.joblib"
export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8
"$PYTHON" -m uvicorn app:app --host "$HOST" --port "$PORT" > reports/server.log 2>&1 &
SERVER_PID=$!

# Đăng ký hàm dọn dẹp khi tiến trình thoát
cleanup() {
    echo "[Cleanup] Dừng máy chủ REST API (PID: $SERVER_PID)..."
    if command -v taskkill.exe >/dev/null 2>&1; then
        taskkill.exe /PID "$SERVER_PID" /T /F >/dev/null 2>&1 || true
    else
        kill "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT INT TERM

# Chờ máy chủ sẵn sàng (tối đa 15 giây)
echo "[3/4] Đang chờ dịch vụ sẵn sàng..."
READY=0
for i in {1..30}; do
    if "$PYTHON" -c "import urllib.request; urllib.request.urlopen('http://$HOST:$PORT/health', timeout=1).read()" >/dev/null 2>&1; then
        READY=1
        echo "-> Dịch vụ đã sẵn sàng sau $((i * 500))ms."
        break
    fi
    sleep 0.5
done

if [ "$READY" -ne 1 ]; then
    echo "LỖI: Máy chủ không phản hồi sau 15 giây. Chi tiết log máy chủ:"
    cat reports/server.log
    exit 1
fi

# 4. Chạy Smoke Test
echo "[4/4] Thực thi Smoke Test gửi yêu cầu HTTP dự đoán thực tế..."
"$PYTHON" smoke.py --host "$HOST" --port "$PORT" --output "reports/smoke.json"

# Ghi nhận biên lai triển khai (receipt.json)
MODEL_HASH=$("$PYTHON" -c "import hashlib, sys; sys.stdout.write(hashlib.sha256(open('deployment/model.joblib','rb').read()).hexdigest())")
RUN_ID=$("$PYTHON" -c "import json, sys; sys.stdout.write(str(json.load(open('deployment/run.json')).get('run_id', 'local')).strip())")

cat <<EOF > deployment/receipt.json
{
  "deployed_at": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")",
  "host": "$HOST",
  "port": $PORT,
  "run_id": "$RUN_ID",
  "model_sha256": "$MODEL_HASH",
  "smoke_passed": true,
  "status": "DEPLOYED_SANDBOX"
}
EOF

echo "-> Ghi nhận biên lai triển khai tại deployment/receipt.json thành công."

# Thực hiện kiểm tra thẩm định cuối cùng
"$PYTHON" pipeline.py verify

echo "=========================================================="
echo " [CD] TRIỂN KHAI VÀ KIỂM THỬ SANDBOX THÀNH CÔNG 100%!"
echo "=========================================================="
