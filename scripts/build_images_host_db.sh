#!/bin/bash
# 该脚本用于从源码构建WeKnora的所有Docker镜像

# 设置颜色
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m' # 无颜色

# 获取项目根目录（脚本所在目录的上一级）
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
PROJECT_ROOT="$( cd "$SCRIPT_DIR/.." && pwd )"

# 版本信息
SCRIPT_VERSION="1.0.0"
SCRIPT_NAME=$(basename "$0")

# 镜像仓库配置
REGISTRY="vnia-vris-registry.crs-huadong1.ctyun.cn/vris"
COMPOSE_FILE="$PROJECT_ROOT/docker-compose-host-db.yml"

# 自动清理配置
AUTO_CLEAN_ENABLED=true              # 是否在构建后自动清理
AUTO_CLEAN_KEEP_VERSIONS=3           # 自动清理时保留的版本数量
CLEAN_BUILD_CACHE=false              # 是否清理构建缓存（默认不清理，保留缓存可加速后续构建）

# 可构建的服务列表（与 start_host_db.sh 中的服务名保持一致）
AVAILABLE_SERVICES=("app" "docreader" "frontend")

# 服务名到容器名的映射（与 start_host_db.sh 保持一致）
get_container_for_service() {
    local service="$1"
    case "$service" in
        frontend)  echo "WeKnora-frontend" ;;
        app)       echo "WeKnora-app" ;;
        docreader) echo "WeKnora-docreader" ;;
        jaeger)    echo "WeKnora-jaeger" ;;
        neo4j)     echo "WeKnora-neo4j" ;;
        *)         echo "" ;;
    esac
}

# 服务名到镜像名的映射
get_image_for_service() {
    local service="$1"
    case "$service" in
        app)       echo "${REGISTRY}/weknora-app" ;;
        docreader) echo "${REGISTRY}/weknora-docreader" ;;
        frontend)  echo "${REGISTRY}/weknora-ui" ;;
        *)         echo "" ;;
    esac
}

# 从本地 Docker 镜像获取最新版本并递增
# 参数1: 镜像名称前缀(可选,如果不传则使用 weknora-app 作为参考镜像)
get_next_version() {
    local image_prefix="${1:-${REGISTRY}/weknora-app}"

    # 将日志输出重定向到 stderr，避免污染返回值
    log_info "正在查询本地镜像 ${image_prefix} 的最新版本..." >&2

    # 获取本地所有该镜像的版本标签,按创建时间排序(最新的在前)
    # 只匹配 vX.Y.Z 格式的标签
    local latest_version=$(docker images --format "{{.Tag}}|{{.CreatedAt}}" "${image_prefix}" 2>/dev/null | \
                          grep "^v[0-9]\+\.[0-9]\+\.[0-9]\+|" | \
                          sort -t'|' -k2 -r | \
                          head -1 | \
                          cut -d'|' -f1)

    if [ -z "$latest_version" ]; then
        # 如果本地没有找到任何版本,提示用户输入
        log_warning "未找到本地 ${image_prefix} 镜像的任何版本" >&2
        echo "" >&2

        # 提示用户输入初始版本号
        local user_version
        while true; do
            read -p "请输入镜像版本号 (格式: v1.0.0): " user_version >&2

            # 验证用户输入的版本号格式
            if [[ "$user_version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                log_success "使用版本号: $user_version" >&2
                echo "$user_version"
                return
            else
                log_error "版本号格式不正确,应该是 vX.Y.Z 格式 (例如: v1.0.0)" >&2
                echo "" >&2
            fi
        done
    fi

    log_info "找到本地最新版本: $latest_version" >&2

    # 去掉 v 前缀
    local version_num="${latest_version#v}"

    # 分割版本号
    local major=$(echo "$version_num" | cut -d. -f1)
    local minor=$(echo "$version_num" | cut -d. -f2)
    local patch=$(echo "$version_num" | cut -d. -f3)

    # patch 版本号加一
    patch=$((patch + 1))

    # 返回新版本号
    local new_version="v${major}.${minor}.${patch}"
    log_success "新版本号: $new_version (基于 $latest_version)" >&2

    echo "$new_version"
}

# 更新 docker-compose 文件中的版本号
update_compose_version() {
    local new_version="$1"

    log_info "更新 docker-compose 文件中的版本号为 $new_version ..."

    # 更新三个服务的镜像版本
    sed -i "s|${REGISTRY}/weknora-app:v[0-9.]*|${REGISTRY}/weknora-app:${new_version}|g" "$COMPOSE_FILE"
    sed -i "s|${REGISTRY}/weknora-docreader:v[0-9.]*|${REGISTRY}/weknora-docreader:${new_version}|g" "$COMPOSE_FILE"
    sed -i "s|${REGISTRY}/weknora-ui:v[0-9.]*|${REGISTRY}/weknora-ui:${new_version}|g" "$COMPOSE_FILE"

    log_success "docker-compose 文件版本号已更新"
}

# 定义基础镜像列表
BASE_IMAGES=(
    "golang:1.24-alpine"
    "alpine:3.23"
    "python:3.10.18-bookworm"
    "node:24-alpine"
    "nginx:stable-alpine"
)

# 显示帮助信息
show_help() {
    echo -e "${GREEN}WeKnora 镜像构建脚本 v${SCRIPT_VERSION}${NC}"
    echo -e "${GREEN}用法:${NC} $0 [选项]"
    echo "选项:"
    echo "  -h, --help            显示帮助信息"
    echo "  -a, --all             构建所有镜像（默认）"
    echo "  -p, --app             仅构建 app 服务镜像"
    echo "  -d, --docreader       仅构建 docreader 服务镜像"
    echo "  -f, --frontend        仅构建 frontend 服务镜像"
    echo "  -c, --clean           清理所有本地镜像"
    echo "  --clean-dangling      仅清理悬空镜像 (<none>:<none>)"
    echo "  --clean-old [N]       清理旧版本镜像，保留最新 N 个版本（默认保留 3 个）"
    echo "  --clean-cache         清理 Docker 构建缓存（保留最近 24 小时）"
    echo "  --no-auto-clean       禁用构建后的自动清理"
    echo "  --keep-versions N     设置自动清理时保留的版本数（默认 3）"
    echo "  -v, --version         显示版本信息"
    echo ""
    echo -e "${CYAN}可构建的服务（与 start_host_db.sh 保持一致）:${NC}"
    echo "  app        - 后端API服务"
    echo "  docreader  - 文档解析服务"
    echo "  frontend   - 前端界面"
    echo ""
    echo -e "${CYAN}自动清理机制（默认启用）:${NC}"
    echo "  构建完成后会自动执行以下清理操作："
    echo "    1. 清理旧版本镜像（保留最新 ${AUTO_CLEAN_KEEP_VERSIONS} 个版本）"
    echo "    2. 清理悬空镜像（<none>:<none>）"
    echo "  ${GREEN}注意：构建缓存默认不会被清理，以保持快速构建${NC}"
    echo "  使用 --no-auto-clean 可禁用自动清理"
    echo "  使用 --keep-versions N 可自定义保留的版本数量"
    echo ""
    echo -e "${CYAN}手动清理选项:${NC}"
    echo "  --clean-dangling      单独清理悬空镜像（不影响构建缓存）"
    echo "  --clean-old [N]       单独清理旧版本镜像（不影响构建缓存）"
    echo "  --clean-cache         单独清理构建缓存（${YELLOW}警告：会增加后续构建时间${NC}）"
    echo ""
    echo -e "${GREEN}重要提示:${NC}"
    echo "  ✓ 所有清理操作都只针对 WeKnora 项目镜像和无标签的悬空镜像"
    echo "  ✓ 基础镜像（golang、alpine、python、node、nginx 等）绝对不会被删除"
    echo "  ✓ 构建缓存默认保留，加速后续构建（除非手动使用 --clean-cache）"
    echo "  ✓ 清理操作完全安全，不会影响项目的正常构建和运行"
    exit 0
}

# 显示版本信息
show_version() {
    # 从本地 Docker 镜像读取最新版本
    local latest_version=$(docker images --format "{{.Tag}}|{{.CreatedAt}}" "${REGISTRY}/weknora-app" 2>/dev/null | \
                          grep "^v[0-9]\+\.[0-9]\+\.[0-9]\+|" | \
                          sort -t'|' -k2 -r | \
                          head -1 | \
                          cut -d'|' -f1)

    # 如果找不到本地版本，尝试从 compose 文件读取
    if [ -z "$latest_version" ]; then
        latest_version=$(grep -oP 'weknora-app:\K[v\d.]+' "$COMPOSE_FILE" 2>/dev/null | head -1)
    fi

    echo -e "${GREEN}WeKnora 镜像构建脚本 v${SCRIPT_VERSION}${NC}"
    echo -e "${GREEN}镜像仓库: ${REGISTRY}${NC}"

    if [ -n "$latest_version" ]; then
        echo -e "${GREEN}本地最新镜像版本: ${latest_version}${NC}"
    else
        echo -e "${YELLOW}未找到本地镜像版本${NC}"
    fi

    echo ""
    echo -e "${CYAN}自动清理配置:${NC}"
    if [ "$AUTO_CLEAN_ENABLED" = true ]; then
        echo -e "  自动清理: ${GREEN}已启用${NC}"
        echo -e "  保留版本数: ${GREEN}${AUTO_CLEAN_KEEP_VERSIONS}${NC}"
        echo -e "  构建缓存清理: ${GREEN}禁用（保留缓存以加速构建）${NC}"
    else
        echo -e "  自动清理: ${YELLOW}已禁用${NC}"
    fi
    echo ""
    echo -e "${CYAN}磁盘使用情况:${NC}"
    echo ""
    docker system df
    exit 0
}

# 日志函数
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

# 用户确认函数
# 参数1: 提示信息
# 参数2: 默认值 (y/n)
# 返回: 0表示是, 1表示否
confirm() {
    local prompt="$1"
    local default="${2:-n}"
    local answer

    if [ "$default" = "y" ]; then
        prompt="$prompt [Y/n]: "
    else
        prompt="$prompt [y/N]: "
    fi

    read -p "$prompt" answer
    answer=${answer:-$default}

    case "$answer" in
        [Yy]|[Yy][Ee][Ss]) return 0 ;;
        *) return 1 ;;
    esac
}

# 检查单个基础镜像
# 参数1: 镜像名称
# 返回: 0表示镜像存在, 1表示不存在
check_base_image() {
    local image="$1"
    if docker image inspect "$image" &> /dev/null; then
        return 0
    else
        return 1
    fi
}

# 拉取基础镜像
# 参数1: 镜像名称
# 返回: 0表示成功, 1表示失败
pull_base_image() {
    local image="$1"
    log_info "正在拉取镜像: $image ..."
    if docker pull "$image"; then
        log_success "镜像 $image 拉取成功"
        return 0
    else
        log_error "镜像 $image 拉取失败"
        return 1
    fi
}

# 检查并处理所有基础镜像
check_and_prepare_base_images() {
    log_info "检查基础镜像..."
    echo ""

    local missing_images=()
    local existing_images=()

    # 检查每个基础镜像的状态
    for image in "${BASE_IMAGES[@]}"; do
        if check_base_image "$image"; then
            existing_images+=("$image")
            echo -e "  ${GREEN}✓${NC} $image ${GREEN}(本地已存在)${NC}"
        else
            missing_images+=("$image")
            echo -e "  ${RED}✗${NC} $image ${YELLOW}(本地不存在)${NC}"
        fi
    done

    echo ""

    # 处理缺失的镜像
    if [ ${#missing_images[@]} -gt 0 ]; then
        log_warning "发现 ${#missing_images[@]} 个缺失的基础镜像"
        echo ""
        echo -e "${YELLOW}缺失的镜像列表:${NC}"
        for image in "${missing_images[@]}"; do
            echo "  - $image"
        done
        echo ""

        if confirm "是否下载缺失的基础镜像?"; then
            for image in "${missing_images[@]}"; do
                if ! pull_base_image "$image"; then
                    log_error "无法下载镜像 $image，构建将无法继续"
                    return 1
                fi
            done
            log_success "所有缺失的基础镜像已下载完成"
        else
            log_error "用户选择不下载缺失的基础镜像，无法继续构建"
            log_info "请手动下载以下镜像后重试:"
            for image in "${missing_images[@]}"; do
                echo "  docker pull $image"
            done
            return 1
        fi
    fi

    # 处理已存在的镜像 - 询问是否更新
    if [ ${#existing_images[@]} -gt 0 ]; then
        echo ""
        log_info "发现 ${#existing_images[@]} 个已存在的基础镜像"
        echo ""

        if confirm "是否检查并更新已存在的基础镜像? (可能需要较长时间)" "n"; then
            log_info "开始更新基础镜像..."
            for image in "${existing_images[@]}"; do
                log_info "检查更新: $image"
                if docker pull "$image"; then
                    log_success "镜像 $image 已更新到最新版本"
                else
                    log_warning "镜像 $image 更新失败，将使用本地版本"
                fi
            done
        else
            log_info "跳过镜像更新，将使用本地现有镜像"
        fi
    fi

    echo ""
    log_success "基础镜像检查完成，准备开始构建"
    echo ""
    return 0
}

# 检查Docker是否已安装
check_docker() {
    log_info "检查Docker环境..."

    if ! command -v docker &> /dev/null; then
        log_error "未安装Docker，请先安装Docker"
        return 1
    fi

    # 检查Docker服务运行状态
    if ! docker info &> /dev/null; then
        log_error "Docker服务未运行，请启动Docker服务"
        return 1
    fi

    log_success "Docker环境检查通过"
    return 0
}

# 清理悬空镜像（dangling images，即 <none>:<none> 镜像）
# 注意：此函数只清理无标签的悬空镜像，不会影响任何有标签的镜像（包括基础镜像）
# 基础镜像（如 golang:1.24-alpine、node:24-alpine 等）都有明确的标签，绝对安全
# 重要：此函数不会清理构建缓存（build cache），构建缓存会被保留以加速后续构建
clean_dangling_images() {
    log_info "检查悬空镜像..."
    log_info "注意：只清理 <none>:<none> 镜像，不会删除任何基础镜像和构建缓存"
    echo ""

    # 获取悬空镜像列表
    local dangling_images=$(docker images -f "dangling=true" -q)

    if [ -z "$dangling_images" ]; then
        log_info "没有发现悬空镜像"
        return 0
    fi

    # 统计悬空镜像数量
    local count=$(echo "$dangling_images" | wc -l)
    log_warning "发现 $count 个悬空镜像 (<none>:<none>)"

    # 显示悬空镜像详情
    echo ""
    echo -e "${YELLOW}待清理的悬空镜像：${NC}"
    docker images -f "dangling=true"
    echo ""

    # 自动清理悬空镜像（仅清理无标签的镜像，基础镜像都有标签，不会被删除）
    log_info "正在清理悬空镜像..."
    if docker image prune -f > /dev/null 2>&1; then
        log_success "悬空镜像清理完成"
        return 0
    else
        log_warning "悬空镜像清理失败"
        return 1
    fi
}

# 清理构建缓存（Build Cache）
# 警告：清理构建缓存会导致下次构建时无法使用缓存，构建时间会大幅增加
# 建议：仅在磁盘空间严重不足时使用此功能
clean_build_cache() {
    log_warning "==================== 清理构建缓存 ===================="
    log_warning "警告：清理构建缓存会导致下次构建时无法使用缓存层"
    log_warning "这将显著增加构建时间（需要重新下载依赖、重新编译等）"
    echo ""

    # 显示当前构建缓存使用情况
    log_info "当前构建缓存使用情况："
    docker builder df
    echo ""

    # 清理构建缓存
    log_info "正在清理构建缓存..."
    if docker builder prune -af --filter "until=24h" > /dev/null 2>&1; then
        log_success "构建缓存清理完成（保留最近 24 小时内的缓存）"
        echo ""
        log_info "清理后的构建缓存使用情况："
        docker builder df
        return 0
    else
        log_error "构建缓存清理失败"
        return 1
    fi
}

# 清理旧版本镜像，保留最新的 N 个版本
# 参数1: 镜像名称前缀（例如：vnia-vris-registry.crs-huadong1.ctyun.cn/vris/weknora-app）
# 参数2: 保留的版本数量（默认为 3）
# 注意：此函数只清理指定前缀的 WeKnora 项目镜像，不会影响基础镜像
# 通过精确匹配 "${image_prefix}:v" 格式，确保只删除 WeKnora 版本镜像
clean_old_versions() {
    local image_prefix="$1"
    local keep_count="${2:-3}"

    log_info "清理 $image_prefix 的旧版本（保留最新 $keep_count 个版本）..."
    log_info "注意：只清理 ${image_prefix}:v* 格式的镜像，基础镜像不受影响"
    echo ""

    # 获取该镜像的所有版本，按创建时间排序（最新的在前）
    # 通过严格匹配 "${image_prefix}:v" 确保只处理 WeKnora 版本镜像
    # 基础镜像（如 golang:1.24-alpine）不符合此格式，不会被匹配
    local all_versions=$(docker images --format "{{.ID}}|{{.Repository}}:{{.Tag}}|{{.CreatedAt}}" | \
                         grep "^.*|${image_prefix}:v" | \
                         sort -t'|' -k3 -r)

    if [ -z "$all_versions" ]; then
        log_info "没有找到 $image_prefix 的任何版本"
        return 0
    fi

    local total_count=$(echo "$all_versions" | wc -l)

    if [ "$total_count" -le "$keep_count" ]; then
        log_info "当前只有 $total_count 个版本，无需清理"
        return 0
    fi

    # 获取需要删除的镜像（跳过前 N 个）
    local images_to_delete=$(echo "$all_versions" | tail -n +$((keep_count + 1)) | cut -d'|' -f2)

    log_warning "将删除 $((total_count - keep_count)) 个旧版本："
    echo "$images_to_delete" | while read -r image; do
        echo "  - $image"
    done
    echo ""

    # 删除旧版本镜像
    echo "$images_to_delete" | while read -r image; do
        log_info "删除镜像: $image"
        if docker rmi "$image" 2>/dev/null; then
            log_success "已删除: $image"
        else
            log_warning "无法删除: $image (可能正在使用)"
        fi
    done

    log_success "旧版本镜像清理完成"
    return 0
}

# 清理所有 WeKnora 旧版本镜像
# 注意：此函数只清理 WeKnora 项目的镜像，基础镜像完全不受影响
# 受保护的基础镜像包括：golang、alpine、python、node、nginx 等官方镜像
clean_all_old_versions() {
    local keep_count="${1:-3}"

    log_info "开始清理所有 WeKnora 服务的旧版本镜像（保留最新 $keep_count 个版本）..."
    log_info "受保护的基础镜像：${BASE_IMAGES[*]}"
    log_info "这些基础镜像不会被删除，只清理 WeKnora 项目镜像"
    echo ""

    clean_old_versions "${REGISTRY}/weknora-app" "$keep_count"
    echo ""
    clean_old_versions "${REGISTRY}/weknora-docreader" "$keep_count"
    echo ""
    clean_old_versions "${REGISTRY}/weknora-ui" "$keep_count"
    echo ""

    # 清理完旧版本后，再清理一次悬空镜像
    clean_dangling_images

    log_success "所有旧版本镜像清理完成"
    log_info "基础镜像已受保护，未被删除"
    return 0
}

# 检测平台
check_platform() {
    log_info "检测系统平台信息..."
    if [ "$(uname -m)" = "x86_64" ]; then
        export PLATFORM="linux/amd64"
        export TARGETARCH="amd64"
    elif [ "$(uname -m)" = "aarch64" ] || [ "$(uname -m)" = "arm64" ]; then
        export PLATFORM="linux/arm64"
        export TARGETARCH="arm64"
    else
        log_warning "未识别的平台类型：$(uname -m)，将使用默认平台 linux/amd64"
        export PLATFORM="linux/amd64"
        export TARGETARCH="amd64"
    fi
    log_info "当前平台：$PLATFORM"
    log_info "当前架构：$TARGETARCH"
}

# 获取版本信息
get_version_info() {
    # 使用全局配置的版本号
    VERSION="$IMAGE_VERSION"
    COMMIT_ID="$IMAGE_VERSION"

    # 获取构建时间
    BUILD_TIME=$(date -u '+%Y-%m-%d %H:%M:%S UTC')

    # 获取Go版本
    if command -v go >/dev/null 2>&1; then
        GO_VERSION=$(go version 2>/dev/null || echo "unknown")
    else
        GO_VERSION="unknown"
    fi

    log_info "版本信息: $VERSION"
    log_info "Commit ID: $COMMIT_ID"
    log_info "构建时间: $BUILD_TIME"
    log_info "Go版本: $GO_VERSION"
}

# 构建应用镜像
build_app_image() {
    # 如果版本号未设置，则获取下一个版本
    if [ -z "$IMAGE_VERSION" ]; then
        IMAGE_VERSION=$(get_next_version "${REGISTRY}/weknora-app")
    fi

    log_info "构建 app 服务镜像 (weknora-app)..."
    log_info "目标镜像: ${REGISTRY}/weknora-app:${IMAGE_VERSION}"

    cd "$PROJECT_ROOT"

    # 获取版本信息
    get_version_info

    docker build \
        --platform $PLATFORM \
        --force-rm \
        --rm \
        --build-arg GOPRIVATE_ARG=${GOPRIVATE:-""} \
        --build-arg GOPROXY_ARG=${GOPROXY:-"https://goproxy.cn,direct"} \
        --build-arg GOSUMDB_ARG=${GOSUMDB:-"off"} \
        --build-arg VERSION_ARG="$VERSION" \
        --build-arg COMMIT_ID_ARG="$COMMIT_ID" \
        --build-arg BUILD_TIME_ARG="$BUILD_TIME" \
        --build-arg APT_MIRROR=${APT_MIRROR:-http://mirrors.ustc.edu.cn} \
        --build-arg GO_VERSION_ARG="$GO_VERSION" \
        -f docker/Dockerfile.app \
        -t ${REGISTRY}/weknora-app:${IMAGE_VERSION} \
        .

    if [ $? -eq 0 ]; then
        log_success "app 服务镜像构建成功: ${REGISTRY}/weknora-app:${IMAGE_VERSION}"

        # 同时打包 latest 标签
        log_info "正在打包 latest 标签..."
        docker tag ${REGISTRY}/weknora-app:${IMAGE_VERSION} ${REGISTRY}/weknora-app:latest

        if [ $? -eq 0 ]; then
            log_success "latest 标签已创建: ${REGISTRY}/weknora-app:latest"
        else
            log_warning "latest 标签创建失败，但不影响构建"
        fi

        return 0
    else
        log_error "app 服务镜像构建失败"
        return 1
    fi
}

# 构建文档读取器镜像
build_docreader_image() {
    # 如果版本号未设置，则获取下一个版本
    if [ -z "$IMAGE_VERSION" ]; then
        IMAGE_VERSION=$(get_next_version "${REGISTRY}/weknora-docreader")
    fi

    log_info "构建 docreader 服务镜像 (weknora-docreader)..."
    log_info "目标镜像: ${REGISTRY}/weknora-docreader:${IMAGE_VERSION}"

    cd "$PROJECT_ROOT"

    # 在 Docker 容器中执行 uv lock 确保 uv.lock 与 pyproject.toml 同步
    log_info "在 Docker 容器中执行 uv lock 同步依赖锁文件..."
    if docker run --rm \
        -v "$PROJECT_ROOT/docreader:/app" \
        -w /app \
        python:3.10.18-bookworm \
        bash -c "pip install uv --break-system-packages -q && uv lock"; then
        log_success "uv lock 执行成功"
    else
        log_error "uv lock 执行失败"
        return 1
    fi

    # 使用 BuildKit 构建，启用缓存挂载功能
    # DOCKER_BUILDKIT=1 启用 BuildKit，支持 --mount=type=cache 缓存依赖包
    DOCKER_BUILDKIT=1 docker build \
        --platform $PLATFORM \
        --force-rm \
        --rm \
        --build-arg PLATFORM=$PLATFORM \
        --build-arg TARGETARCH=$TARGETARCH \
        --build-arg APT_MIRROR=${APT_MIRROR:-http://mirrors.ustc.edu.cn} \
        -f docker/Dockerfile.docreader \
        -t ${REGISTRY}/weknora-docreader:${IMAGE_VERSION} \
        .

    if [ $? -eq 0 ]; then
        log_success "docreader 服务镜像构建成功: ${REGISTRY}/weknora-docreader:${IMAGE_VERSION}"

        # 同时打包 latest 标签
        log_info "正在打包 latest 标签..."
        docker tag ${REGISTRY}/weknora-docreader:${IMAGE_VERSION} ${REGISTRY}/weknora-docreader:latest

        if [ $? -eq 0 ]; then
            log_success "latest 标签已创建: ${REGISTRY}/weknora-docreader:latest"
        else
            log_warning "latest 标签创建失败，但不影响构建"
        fi

        return 0
    else
        log_error "docreader 服务镜像构建失败"
        return 1
    fi
}

# 构建前端镜像
build_frontend_image() {
    # 如果版本号未设置，则获取下一个版本
    if [ -z "$IMAGE_VERSION" ]; then
        IMAGE_VERSION=$(get_next_version "${REGISTRY}/weknora-ui")
    fi

    log_info "构建 frontend 服务镜像 (weknora-ui)..."
    log_info "目标镜像: ${REGISTRY}/weknora-ui:${IMAGE_VERSION}"

    cd "$PROJECT_ROOT"

    docker build \
        --platform $PLATFORM \
        --force-rm \
        --rm \
        -f frontend/Dockerfile \
        -t ${REGISTRY}/weknora-ui:${IMAGE_VERSION} \
        frontend/

    if [ $? -eq 0 ]; then
        log_success "frontend 服务镜像构建成功: ${REGISTRY}/weknora-ui:${IMAGE_VERSION}"

        # 同时打包 latest 标签
        log_info "正在打包 latest 标签..."
        docker tag ${REGISTRY}/weknora-ui:${IMAGE_VERSION} ${REGISTRY}/weknora-ui:latest

        if [ $? -eq 0 ]; then
            log_success "latest 标签已创建: ${REGISTRY}/weknora-ui:latest"
        else
            log_warning "latest 标签创建失败，但不影响构建"
        fi

        return 0
    else
        log_error "frontend 服务镜像构建失败"
        return 1
    fi
}

# 构建所有镜像
build_all_images() {
    # 获取下一个版本号（使用 weknora-app 作为参考镜像）
    IMAGE_VERSION=$(get_next_version "${REGISTRY}/weknora-app")

    log_info "开始构建所有镜像..."
    log_info "目标仓库: ${REGISTRY}"
    log_info "目标版本: ${IMAGE_VERSION}"
    echo ""

    local app_result=0
    local docreader_result=0
    local frontend_result=0

    # 构建应用镜像
    build_app_image
    app_result=$?

    # 构建文档读取器镜像
    build_docreader_image
    docreader_result=$?

    # 构建前端镜像
    build_frontend_image
    frontend_result=$?

    # 显示构建结果
    echo ""
    log_info "=== 构建结果 ==="
    if [ $app_result -eq 0 ]; then
        log_success "✓ ${REGISTRY}/weknora-app:${IMAGE_VERSION}"
        log_success "✓ ${REGISTRY}/weknora-app:latest"
    else
        log_error "✗ ${REGISTRY}/weknora-app:${IMAGE_VERSION}"
    fi

    if [ $docreader_result -eq 0 ]; then
        log_success "✓ ${REGISTRY}/weknora-docreader:${IMAGE_VERSION}"
        log_success "✓ ${REGISTRY}/weknora-docreader:latest"
    else
        log_error "✗ ${REGISTRY}/weknora-docreader:${IMAGE_VERSION}"
    fi

    if [ $frontend_result -eq 0 ]; then
        log_success "✓ ${REGISTRY}/weknora-ui:${IMAGE_VERSION}"
        log_success "✓ ${REGISTRY}/weknora-ui:latest"
    else
        log_error "✗ ${REGISTRY}/weknora-ui:${IMAGE_VERSION}"
    fi

    if [ $app_result -eq 0 ] && [ $docreader_result -eq 0 ] && [ $frontend_result -eq 0 ]; then
        # 构建成功后更新 docker-compose 文件
        update_compose_version "$IMAGE_VERSION"
        echo ""

        # 自动清理镜像（如果启用）
        if [ "$AUTO_CLEAN_ENABLED" = true ]; then
            log_info "==================== 开始自动清理镜像 ===================="
            echo ""

            # 1. 清理旧版本镜像（保留最新的 N 个版本）
            log_info "步骤 1/2: 清理旧版本镜像"
            clean_all_old_versions "$AUTO_CLEAN_KEEP_VERSIONS"
            echo ""

            # 2. 清理悬空镜像（<none>:<none>）
            log_info "步骤 2/2: 清理悬空镜像"
            clean_dangling_images
            echo ""

            log_success "==================== 自动清理完成 ===================="
            echo ""
        else
            log_info "自动清理已禁用，跳过清理步骤"
            echo ""
        fi

        log_success "所有镜像构建完成！"
        return 0
    else
        log_error "部分镜像构建失败，docker-compose 文件版本未更新"
        return 1
    fi
}

# 清理本地镜像
clean_images() {
    log_info "清理本地WeKnora镜像..."

    # 停止相关容器
    log_info "停止相关容器..."
    docker stop $(docker ps -q --filter "ancestor=${REGISTRY}/weknora-app:${IMAGE_VERSION}" 2>/dev/null) 2>/dev/null || true
    docker stop $(docker ps -q --filter "ancestor=${REGISTRY}/weknora-docreader:${IMAGE_VERSION}" 2>/dev/null) 2>/dev/null || true
    docker stop $(docker ps -q --filter "ancestor=${REGISTRY}/weknora-ui:${IMAGE_VERSION}" 2>/dev/null) 2>/dev/null || true

    # 删除相关容器
    log_info "删除相关容器..."
    docker rm $(docker ps -aq --filter "ancestor=${REGISTRY}/weknora-app:${IMAGE_VERSION}" 2>/dev/null) 2>/dev/null || true
    docker rm $(docker ps -aq --filter "ancestor=${REGISTRY}/weknora-docreader:${IMAGE_VERSION}" 2>/dev/null) 2>/dev/null || true
    docker rm $(docker ps -aq --filter "ancestor=${REGISTRY}/weknora-ui:${IMAGE_VERSION}" 2>/dev/null) 2>/dev/null || true

    # 删除镜像
    log_info "删除本地镜像..."
    docker rmi ${REGISTRY}/weknora-app:${IMAGE_VERSION} 2>/dev/null || true
    docker rmi ${REGISTRY}/weknora-docreader:${IMAGE_VERSION} 2>/dev/null || true
    docker rmi ${REGISTRY}/weknora-ui:${IMAGE_VERSION} 2>/dev/null || true

    # 注意：不执行 docker image prune -f，保留本地依赖镜像以便后续复用
    log_info "跳过清理依赖镜像，以便后续构建复用"

    log_success "镜像清理完成"
    return 0
}

# 解析命令行参数
BUILD_ALL=false
BUILD_APP=false
BUILD_DOCREADER=false
BUILD_FRONTEND=false
CLEAN_IMAGES=false
CLEAN_DANGLING=false
CLEAN_OLD=false
CLEAN_CACHE=false
KEEP_VERSIONS=3

# 没有参数时默认构建所有镜像
if [ $# -eq 0 ]; then
    BUILD_ALL=true
fi

while [ "$1" != "" ]; do
    case $1 in
        -h | --help )       show_help
                            ;;
        -a | --all )        BUILD_ALL=true
                            ;;
        -p | --app )        BUILD_APP=true
                            ;;
        -d | --docreader )  BUILD_DOCREADER=true
                            ;;
        -f | --frontend )   BUILD_FRONTEND=true
                            ;;
        -c | --clean )      CLEAN_IMAGES=true
                            ;;
        --clean-dangling )  CLEAN_DANGLING=true
                            ;;
        --clean-old )       CLEAN_OLD=true
                            # 检查下一个参数是否是数字
                            if [[ "$2" =~ ^[0-9]+$ ]]; then
                                KEEP_VERSIONS=$2
                                shift
                            fi
                            ;;
        --clean-cache )     CLEAN_CACHE=true
                            ;;
        --no-auto-clean )   AUTO_CLEAN_ENABLED=false
                            ;;
        --keep-versions )   shift
                            if [[ "$1" =~ ^[0-9]+$ ]]; then
                                AUTO_CLEAN_KEEP_VERSIONS=$1
                            else
                                log_error "无效的版本数量: $1"
                                exit 1
                            fi
                            ;;
        -v | --version )    show_version
                            ;;
        * )                 log_error "未知选项: $1"
                            show_help
                            ;;
    esac
    shift
done

# 检查Docker环境
check_docker
if [ $? -ne 0 ]; then
    exit 1
fi

# 检测平台
check_platform

# 执行清理操作
if [ "$CLEAN_IMAGES" = true ]; then
    clean_images
    exit $?
fi

# 仅清理悬空镜像
if [ "$CLEAN_DANGLING" = true ]; then
    clean_dangling_images
    exit $?
fi

# 清理旧版本镜像
if [ "$CLEAN_OLD" = true ]; then
    clean_all_old_versions "$KEEP_VERSIONS"
    exit $?
fi

# 清理构建缓存
if [ "$CLEAN_CACHE" = true ]; then
    clean_build_cache
    exit $?
fi

# 检查并准备基础镜像
check_and_prepare_base_images
if [ $? -ne 0 ]; then
    log_error "基础镜像准备失败，退出构建"
    exit 1
fi

# 执行构建操作
if [ "$BUILD_ALL" = true ]; then
    build_all_images
    exit $?
fi

if [ "$BUILD_APP" = true ]; then
    build_app_image
    exit $?
fi

if [ "$BUILD_DOCREADER" = true ]; then
    build_docreader_image
    exit $?
fi

if [ "$BUILD_FRONTEND" = true ]; then
    build_frontend_image
    exit $?
fi

exit 0 