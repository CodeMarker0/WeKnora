#!/bin/bash
# 该脚本用于启动/停止使用主机数据库的docker-compose服务
# 适配 docker-compose-host-db.yml 配置文件

# 设置颜色
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # 无颜色

# 获取项目根目录（脚本所在目录的上一级）
SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
PROJECT_ROOT="$( cd "$SCRIPT_DIR/.." && pwd )"

# Docker Compose 配置文件
COMPOSE_FILE="docker-compose-host-db.yml"

# 版本信息
VERSION="2.1.0"
SCRIPT_NAME=$(basename "$0")

# 可用的服务列表（与 docker-compose-host-db.yml 和 build_images_host_db.sh 保持一致）
# 注意：build_images_host_db.sh 只构建 app, docreader, frontend 三个服务的镜像
#       jaeger 和 neo4j 使用官方镜像，不需要构建
AVAILABLE_SERVICES=("frontend" "app" "docreader" "jaeger" "neo4j")

# 镜像仓库配置（与 build_images_host_db.sh 保持一致）
REGISTRY="vnia-vris-registry.crs-huadong1.ctyun.cn/vris"

# 显示帮助信息
show_help() {
    printf "%b\n" "${GREEN}WeKnora 启动脚本 (Host DB) v${VERSION}${NC}"
    printf "%b\n" "${GREEN}用法:${NC} $0 [选项] [服务名...]"
    echo ""
    echo "选项:"
    echo "  -h, --help           显示帮助信息"
    echo "  -u, --up [服务...]   启动服务（默认使用本地镜像）"
    echo "  -s, --stop [服务...] 停止指定服务（不指定则停止所有，包括 Neo4j）"
    echo "  -d, --down [服务...] 停止并清除指定服务（删除容器和网络，包括 Neo4j）"
    echo "  --rm [服务...]       停止、清除服务并删除相关数据卷（谨慎使用，会删除数据！）"
    echo "  -c, --check          检查环境并诊断问题"
    echo "  -r, --restart        重新构建并重启指定容器"
    echo "  -l, --list           列出所有正在运行的容器（包括 Neo4j）"
    echo "  -p, --pull [服务...] 拉取指定服务的镜像（不指定则拉取所有）"
    echo "  --remote             启动时拉取最新远程镜像"
    echo "  --neo4j              同时启动 Neo4j 图数据库服务（默认不启动）"
    echo "  -v, --version        显示版本信息"
    echo ""
    printf "%b\n" "${CYAN}可用的服务:${NC}"
    echo "  frontend   - 前端界面"
    echo "  app        - 后端API服务"
    echo "  docreader  - 文档解析服务"
    echo "  jaeger     - 链路追踪服务"
    echo "  neo4j      - 图数据库服务（需要 --neo4j 参数显式启用）"
    echo ""
    printf "%b\n" "${CYAN}数据卷说明:${NC}"
    echo "  weknora_neo4j-data   - Neo4j 图数据库数据"
    echo "  weknora_jaeger_data  - Jaeger 链路追踪数据"
    echo "  weknora_data-files   - 应用文件数据"
    echo ""
    printf "%b\n" "${CYAN}GPU 支持配置:${NC}"
    echo "  GPU 支持通过 .env 文件中的 USE_GPU 变量控制："
    echo "    USE_GPU=false  - 禁用 GPU（默认，适用于 Windows 或无 GPU 环境）"
    echo "    USE_GPU=true   - 启用 GPU（仅适用于 Linux + NVIDIA Container Runtime）"
    echo ""
    echo "  ${YELLOW}注意：${NC}"
    echo "    - Windows 系统不支持 NVIDIA Container Runtime，必须设置 USE_GPU=false"
    echo "    - Linux 系统启用 GPU 前需先安装 NVIDIA Container Runtime"
    echo "    - 启用 GPU 后会自动加载 docker-compose-host-db.gpu.yml 配置"
    echo ""
    echo "示例:"
    echo "  $0                    # 使用本地镜像启动所有服务（不含 neo4j）"
    echo "  $0 --neo4j            # 使用本地镜像启动所有服务（含 neo4j）"
    echo "  $0 -u app docreader   # 只启动 app 和 docreader 服务"
    echo "  $0 -s                 # 停止所有服务（包括 neo4j）"
    echo "  $0 -s app             # 停止 app 服务"
    echo "  $0 -d                 # 停止并清除所有服务（包括 neo4j）"
    echo "  $0 -d frontend        # 停止并清除 frontend 服务"
    echo "  $0 --rm               # 停止、清除所有服务并删除所有数据卷（包括 neo4j-data）"
    echo "  $0 --rm neo4j         # 停止、清除 neo4j 服务并删除其数据卷"
    echo "  $0 -p app             # 只拉取 app 服务的镜像"
    echo "  $0 --remote           # 拉取最新镜像并启动所有服务（不含 neo4j）"
    echo "  $0 --remote --neo4j   # 拉取最新镜像并启动所有服务（含 neo4j）"
    exit 0
}

# 显示版本信息
show_version() {
    printf "%b\n" "${GREEN}WeKnora 启动脚本 (Host DB) v${VERSION}${NC}"
    exit 0
}

# 日志函数
log_info() {
    printf "%b\n" "${BLUE}[INFO]${NC} $1"
}

log_warning() {
    printf "%b\n" "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    printf "%b\n" "${RED}[ERROR]${NC} $1"
}

log_success() {
    printf "%b\n" "${GREEN}[SUCCESS]${NC} $1"
}

# 选择可用的 Docker Compose 命令（优先 docker compose，其次 docker-compose）
DOCKER_COMPOSE_BIN=""
DOCKER_COMPOSE_SUBCMD=""

detect_compose_cmd() {
    # 优先使用 Docker Compose 插件
    if docker compose version &> /dev/null; then
        DOCKER_COMPOSE_BIN="docker"
        DOCKER_COMPOSE_SUBCMD="compose"
        return 0
    fi

    # 回退到 docker-compose (v1)
    if command -v docker-compose &> /dev/null; then
        if docker-compose version &> /dev/null; then
            DOCKER_COMPOSE_BIN="docker-compose"
            DOCKER_COMPOSE_SUBCMD=""
            return 0
        fi
    fi

    # 都不可用
    return 1
}

# 执行 docker compose 命令的辅助函数
# 如果 ENABLE_NEO4J=true，会自动添加 --profile neo4j 参数
# 如果 USE_GPU=true，会自动加载 GPU 配置覆盖文件
run_compose() {
    local profile_args=""
    local gpu_override=""

    if [ "$ENABLE_NEO4J" = true ]; then
        profile_args="--profile neo4j"
    fi

    # 检查是否启用 GPU（从环境变量或 .env 文件读取）
    local use_gpu="${USE_GPU:-false}"
    if [ "$use_gpu" = "true" ]; then
        local gpu_compose_file="${PROJECT_ROOT}/docker-compose-host-db.gpu.yml"
        if [ -f "$gpu_compose_file" ]; then
            gpu_override="-f $gpu_compose_file"
            log_info "GPU 支持已启用，加载 GPU 配置文件"
        else
            log_warning "USE_GPU=true 但未找到 GPU 配置文件: $gpu_compose_file"
        fi
    fi

    if [ "$DOCKER_COMPOSE_BIN" = "docker" ]; then
        docker compose -f "$COMPOSE_FILE" $gpu_override $profile_args "$@"
    else
        docker-compose -f "$COMPOSE_FILE" $gpu_override $profile_args "$@"
    fi
}

# 检查并创建.env文件
check_env_file() {
    log_info "检查环境变量配置..."
    if [ ! -f "$PROJECT_ROOT/.env" ]; then
        log_warning ".env 文件不存在，将从模板创建"
        if [ -f "$PROJECT_ROOT/.env.example" ]; then
            cp "$PROJECT_ROOT/.env.example" "$PROJECT_ROOT/.env"
            log_success "已从 .env.example 创建 .env 文件"
        else
            log_error "未找到 .env.example 模板文件，无法创建 .env 文件"
            return 1
        fi
    else
        log_info ".env 文件已存在"
    fi

    return 0
}

# 检查Docker是否已安装
check_docker() {
    log_info "检查Docker环境..."

    if ! command -v docker &> /dev/null; then
        log_error "未安装Docker，请先安装Docker"
        return 1
    fi

    # 检查并选择可用的 Docker Compose 命令
    if detect_compose_cmd; then
        if [ "$DOCKER_COMPOSE_BIN" = "docker" ]; then
            log_info "已检测到 Docker Compose 插件 (docker compose)"
        else
            log_info "已检测到 docker-compose (v1)"
        fi
    else
        log_error "未检测到 Docker Compose（既没有 docker compose 也没有 docker-compose）。请安装其中之一。"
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

check_platform() {
    # 检测当前系统平台
    log_info "检测系统平台信息..."
    if [ "$(uname -m)" = "x86_64" ]; then
        export PLATFORM="linux/amd64"
    elif [ "$(uname -m)" = "aarch64" ] || [ "$(uname -m)" = "arm64" ]; then
        export PLATFORM="linux/arm64"
    else
        log_warning "未识别的平台类型：$(uname -m)，将使用默认平台 linux/amd64"
        export PLATFORM="linux/amd64"
    fi
    log_info "当前平台：$PLATFORM"
}

# 从 docker-compose 文件中读取服务的镜像名
# 参数: $1 - 服务名
get_image_for_service() {
    local service="$1"
    local compose_file="$PROJECT_ROOT/$COMPOSE_FILE"

    # 检查 compose 文件是否存在
    if [ ! -f "$compose_file" ]; then
        log_warning "配置文件 $compose_file 不存在，无法读取镜像信息"
        return 1
    fi

    # 从 docker-compose 文件中提取指定服务的 image 字段
    # 使用 awk 解析 YAML 格式
    local image=""
    image=$(awk -v svc="$service" '
        BEGIN { in_service = 0; found = 0 }
        /^  [a-zA-Z0-9_-]+:/ {
            # 匹配服务定义行（两个空格开头）
            gsub(/^  /, "")
            gsub(/:.*$/, "")
            if ($0 == svc) {
                in_service = 1
            } else {
                in_service = 0
            }
            next
        }
        in_service && /^    image:/ {
            # 匹配 image 行（四个空格开头）
            gsub(/^    image: */, "")
            gsub(/[ \t\r\n]+$/, "")
            print
            found = 1
            exit
        }
    ' "$compose_file")

    if [ -n "$image" ]; then
        echo "$image"
    else
        # 如果无法解析，返回空
        echo ""
    fi
}

# 服务名到容器名的映射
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

# 验证服务名是否有效
validate_services() {
    local services=("$@")
    local invalid_services=()

    for service in "${services[@]}"; do
        local found=false
        for valid_service in "${AVAILABLE_SERVICES[@]}"; do
            if [ "$service" = "$valid_service" ]; then
                found=true
                break
            fi
        done
        if [ "$found" = false ]; then
            invalid_services+=("$service")
        fi
    done

    if [ ${#invalid_services[@]} -gt 0 ]; then
        log_error "无效的服务名: ${invalid_services[*]}"
        printf "%b\n" "${CYAN}可用的服务: ${AVAILABLE_SERVICES[*]}${NC}"
        return 1
    fi
    return 0
}

# 检查本地镜像是否存在，返回缺失镜像列表
# 参数: 服务列表（可选，为空则检查所有）
check_local_images() {
    local services=("$@")

    # 如果没有指定服务，检查所有服务（但排除未启用的 neo4j）
    if [ ${#services[@]} -eq 0 ]; then
        for svc in "${AVAILABLE_SERVICES[@]}"; do
            # 如果 neo4j 未启用，跳过 neo4j
            if [ "$svc" = "neo4j" ] && [ "$ENABLE_NEO4J" != true ]; then
                continue
            fi
            services+=("$svc")
        done
    fi

    log_info "检查本地镜像..."
    MISSING_IMAGES=()
    MISSING_SERVICES=()

    for service in "${services[@]}"; do
        local image=$(get_image_for_service "$service")
        if [ -n "$image" ]; then
            if ! docker image inspect "$image" &> /dev/null; then
                MISSING_IMAGES+=("$image")
                MISSING_SERVICES+=("$service")
            fi
        fi
    done

    if [ ${#MISSING_IMAGES[@]} -gt 0 ]; then
        log_warning "以下本地镜像不存在:"
        for i in "${!MISSING_IMAGES[@]}"; do
            printf "%b\n" "${YELLOW}  - ${MISSING_SERVICES[$i]}: ${MISSING_IMAGES[$i]}${NC}"
        done
        return 1
    fi

    log_success "所有本地镜像已就绪"
    return 0
}

# 询问用户是否拉取缺失镜像
ask_pull_missing_images() {
    echo ""
    printf "%b" "${BLUE}是否需要从远程拉取缺失的镜像? [Y/n]: ${NC}"
    read -r answer

    # 默认为 Y
    if [ -z "$answer" ] || [ "$answer" = "Y" ] || [ "$answer" = "y" ]; then
        log_info "开始拉取缺失的镜像..."
        for img in "${MISSING_IMAGES[@]}"; do
            log_info "正在拉取: $img"
            if docker pull "$img"; then
                log_success "成功拉取: $img"
            else
                log_error "拉取失败: $img"
                return 1
            fi
        done
        log_success "所有缺失镜像已拉取完成"
        return 0
    else
        log_info "已取消拉取，退出启动流程"
        return 1
    fi
}

# 拉取Docker镜像
# 参数: 服务列表（可选，为空则拉取所有）
pull_images() {
    local services=("$@")

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        return 1
    fi

    # 检查.env文件
    check_env_file

    check_platform

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    if [ ${#services[@]} -eq 0 ]; then
        log_info "正在拉取所有服务的最新镜像..."
        PLATFORM=$PLATFORM run_compose pull
    else
        # 验证服务名
        validate_services "${services[@]}"
        if [ $? -ne 0 ]; then
            return 1
        fi

        log_info "正在拉取指定服务的镜像: ${services[*]}"
        PLATFORM=$PLATFORM run_compose pull "${services[@]}"
    fi

    if [ $? -ne 0 ]; then
        log_error "镜像拉取失败"
        return 1
    fi

    log_success "镜像已成功拉取到最新版本"

    # 显示拉取的镜像信息
    log_info "已拉取的镜像:"
    docker images --format "table {{.Repository}}\t{{.Tag}}\t{{.CreatedAt}}\t{{.Size}}" | head -10

    return 0
}

# 启动Docker容器
# 参数: $1 - 是否使用本地镜像模式 (true/false)
# 后续参数: 服务列表（可选，为空则启动所有）
start_docker() {
    local use_local_mode="${1:-true}"
    shift
    local services=("$@")

    log_info "正在启动Docker容器（使用主机数据库配置）..."

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        return 1
    fi

    # 检查.env文件
    check_env_file

    # 读取.env文件
    source "$PROJECT_ROOT/.env"

    check_platform

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    # 检查 compose 文件是否存在
    if [ ! -f "$COMPOSE_FILE" ]; then
        log_error "配置文件 $COMPOSE_FILE 不存在"
        return 1
    fi

    # 验证服务名（如果指定了服务）
    if [ ${#services[@]} -gt 0 ]; then
        validate_services "${services[@]}"
        if [ $? -ne 0 ]; then
            return 1
        fi
    fi

    if [ "$use_local_mode" = true ]; then
        # 本地模式：检查镜像是否存在，不存在则询问是否拉取
        check_local_images "${services[@]}"
        if [ $? -ne 0 ]; then
            ask_pull_missing_images
            if [ $? -ne 0 ]; then
                return 1
            fi
        fi

        # 使用本地镜像启动
        if [ ${#services[@]} -eq 0 ]; then
            log_info "启动所有服务容器（使用本地镜像）..."
            PLATFORM=$PLATFORM run_compose up -d
        else
            log_info "启动指定服务容器（使用本地镜像）: ${services[*]}"
            PLATFORM=$PLATFORM run_compose up -d "${services[@]}"
        fi
    else
        # 远程模式：拉取最新镜像后启动
        if [ ${#services[@]} -eq 0 ]; then
            log_info "启动所有服务容器（拉取最新镜像）..."
            PLATFORM=$PLATFORM run_compose up --pull always -d
        else
            log_info "启动指定服务容器（拉取最新镜像）: ${services[*]}"
            PLATFORM=$PLATFORM run_compose up --pull always -d "${services[@]}"
        fi
    fi

    if [ $? -ne 0 ]; then
        log_error "Docker容器启动失败"
        return 1
    fi

    if [ ${#services[@]} -eq 0 ]; then
        log_success "所有Docker容器已成功启动"
    else
        log_success "指定的Docker容器已成功启动: ${services[*]}"
    fi

    # 显示容器状态
    log_info "当前容器状态:"
    run_compose ps

    return 0
}

# 停止Docker容器
# 参数: 服务列表（可选，为空则停止所有）
stop_docker() {
    local services=("$@")

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        # 即使检查失败也尝试停止，以防万一
        log_warning "Docker环境检查失败，仍将尝试停止容器..."
    fi

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    if [ ${#services[@]} -eq 0 ]; then
        log_info "正在停止所有Docker容器（包括 Neo4j）..."

        # 强制启用 neo4j profile 以确保 neo4j 也被停止
        local original_neo4j=$ENABLE_NEO4J
        ENABLE_NEO4J=true
        run_compose stop
        local stop_result=$?
        ENABLE_NEO4J=$original_neo4j

        # 备用方案：直接停止 neo4j 容器（如果仍在运行）
        if docker ps --format '{{.Names}}' | grep -q "^WeKnora-neo4j$"; then
            log_info "使用备用方案停止 Neo4j 容器..."
            docker stop WeKnora-neo4j 2>/dev/null
        fi

        if [ $stop_result -ne 0 ]; then
            log_error "Docker容器停止失败"
            return 1
        fi
    else
        # 验证服务名
        validate_services "${services[@]}"
        if [ $? -ne 0 ]; then
            return 1
        fi

        log_info "正在停止指定服务: ${services[*]}"

        # 检查是否包含 neo4j
        local has_neo4j=false
        for service in "${services[@]}"; do
            if [ "$service" = "neo4j" ]; then
                has_neo4j=true
                break
            fi
        done

        if [ "$has_neo4j" = true ]; then
            # 临时启用 neo4j profile
            local original_neo4j=$ENABLE_NEO4J
            ENABLE_NEO4J=true
            run_compose stop "${services[@]}"
            local stop_result=$?
            ENABLE_NEO4J=$original_neo4j

            # 备用方案
            if docker ps --format '{{.Names}}' | grep -q "^WeKnora-neo4j$"; then
                log_info "使用备用方案停止 Neo4j 容器..."
                docker stop WeKnora-neo4j 2>/dev/null
            fi
        else
            run_compose stop "${services[@]}"
            local stop_result=$?
        fi

        if [ $stop_result -ne 0 ]; then
            log_error "Docker容器停止失败"
            return 1
        fi
    fi

    if [ ${#services[@]} -eq 0 ]; then
        log_success "所有Docker容器已停止"
    else
        log_success "指定的Docker容器已停止: ${services[*]}"
    fi

    # 显示容器状态（启用 neo4j profile 以显示 neo4j 状态）
    log_info "当前容器状态:"
    local original_neo4j=$ENABLE_NEO4J
    ENABLE_NEO4J=true
    run_compose ps -a
    ENABLE_NEO4J=$original_neo4j

    return 0
}

# 停止并清除Docker容器（删除容器和网络）
# 参数: 服务列表（可选，为空则清除所有）
down_docker() {
    local services=("$@")

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        log_warning "Docker环境检查失败，仍将尝试清除容器..."
    fi

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    if [ ${#services[@]} -eq 0 ]; then
        log_info "正在停止并清除所有Docker容器（包括 Neo4j）..."

        # 强制启用 neo4j profile 以确保 neo4j 也被清理
        local original_neo4j=$ENABLE_NEO4J
        ENABLE_NEO4J=true
        run_compose down --remove-orphans
        local compose_result=$?
        ENABLE_NEO4J=$original_neo4j

        # 如果 compose down 失败或容器仍然存在，使用备用方案
        local containers=(
            "WeKnora-frontend"
            "WeKnora-app"
            "WeKnora-docreader"
            "WeKnora-jaeger"
            "WeKnora-neo4j"
        )

        local any_running=false
        for container in "${containers[@]}"; do
            if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
                any_running=true
                break
            fi
        done

        if [ "$any_running" = true ]; then
            log_warning "发现仍有容器存在，使用备用方案直接停止并删除..."

            for container in "${containers[@]}"; do
                if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
                    log_info "正在停止容器: $container"
                    docker stop "$container" 2>/dev/null
                    log_info "正在删除容器: $container"
                    docker rm -f "$container" 2>/dev/null
                    if [ $? -eq 0 ]; then
                        log_success "已删除容器: $container"
                    else
                        log_warning "删除容器失败: $container"
                    fi
                fi
            done
        fi

        # 最终检查
        local still_running=false
        for container in "${containers[@]}"; do
            if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
                still_running=true
                log_error "容器仍然存在: $container"
            fi
        done

        if [ "$still_running" = true ]; then
            log_error "部分Docker容器清除失败，请手动检查"
            return 1
        fi

        log_success "所有Docker容器已停止并清除"
    else
        # 验证服务名
        validate_services "${services[@]}"
        if [ $? -ne 0 ]; then
            return 1
        fi

        log_info "正在停止并清除指定服务: ${services[*]}"

        # 检查是否包含 neo4j
        local has_neo4j=false
        for service in "${services[@]}"; do
            if [ "$service" = "neo4j" ]; then
                has_neo4j=true
                break
            fi
        done

        # 对指定服务逐个停止和删除
        for service in "${services[@]}"; do
            local container=$(get_container_for_service "$service")
            if [ -n "$container" ]; then
                log_info "正在处理服务: $service (容器: $container)"

                # 如果是 neo4j 服务，临时启用 profile
                if [ "$service" = "neo4j" ]; then
                    local original_neo4j=$ENABLE_NEO4J
                    ENABLE_NEO4J=true
                    run_compose stop "$service" 2>/dev/null
                    ENABLE_NEO4J=$original_neo4j
                else
                    run_compose stop "$service" 2>/dev/null
                fi

                # 再删除容器
                if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
                    docker rm -f "$container" 2>/dev/null
                    if [ $? -eq 0 ]; then
                        log_success "已清除服务: $service"
                    else
                        log_warning "清除服务失败: $service"
                    fi
                else
                    log_info "服务 $service 的容器不存在，跳过"
                fi
            fi
        done

        log_success "指定的Docker服务已停止并清除: ${services[*]}"
    fi

    return 0
}

# 服务名到数据卷名的映射
get_volumes_for_service() {
    local service="$1"
    case "$service" in
        neo4j)     echo "weknora_neo4j-data" ;;
        jaeger)    echo "weknora_jaeger_data" ;;
        app)       echo "weknora_data-files" ;;
        *)         echo "" ;;
    esac
}

# 获取所有数据卷列表
get_all_volumes() {
    echo "weknora_neo4j-data weknora_jaeger_data weknora_data-files"
}

# 停止、清除服务并删除相关卷（谨慎使用）
# 参数: 服务列表（可选，为空则清除所有）
remove_docker() {
    local services=("$@")

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        log_warning "Docker环境检查失败，仍将尝试清除..."
    fi

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    if [ ${#services[@]} -eq 0 ]; then
        # 警告用户
        printf "%b\n" "${RED}警告: 此操作将删除所有容器、网络和数据卷（包括 Neo4j 数据）！${NC}"
        printf "%b\n" "${YELLOW}将删除以下数据卷:${NC}"
        printf "%b\n" "${YELLOW}  - weknora_neo4j-data (Neo4j 图数据库数据)${NC}"
        printf "%b\n" "${YELLOW}  - weknora_jaeger_data (Jaeger 链路追踪数据)${NC}"
        printf "%b\n" "${YELLOW}  - weknora_data-files (应用文件数据)${NC}"
        printf "%b" "${YELLOW}确定要继续吗? [y/N]: ${NC}"
        read -r answer

        if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
            log_info "已取消操作"
            return 0
        fi

        log_info "正在停止、清除所有Docker容器并删除数据卷..."

        # 强制启用 neo4j profile 以确保 neo4j 容器也被清理
        local original_neo4j=$ENABLE_NEO4J
        ENABLE_NEO4J=true
        run_compose down --remove-orphans --volumes
        local compose_result=$?
        ENABLE_NEO4J=$original_neo4j

        # 确保所有容器都被清理（备用方案）
        local containers=(
            "WeKnora-frontend"
            "WeKnora-app"
            "WeKnora-docreader"
            "WeKnora-jaeger"
            "WeKnora-neo4j"
        )

        for container in "${containers[@]}"; do
            if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
                log_info "正在强制删除容器: $container"
                docker rm -f "$container" 2>/dev/null
            fi
        done

        # 强制删除所有相关数据卷（确保 neo4j-data 被删除）
        log_info "正在删除所有数据卷..."
        local all_volumes=$(get_all_volumes)
        for volume in $all_volumes; do
            if docker volume ls -q | grep -q "^${volume}$"; then
                log_info "删除数据卷: $volume"
                docker volume rm -f "$volume" 2>/dev/null
                if [ $? -eq 0 ]; then
                    log_success "已删除数据卷: $volume"
                else
                    log_warning "删除数据卷失败: $volume"
                fi
            else
                log_info "数据卷不存在，跳过: $volume"
            fi
        done

        log_success "所有Docker容器、网络和数据卷已清除"
    else
        # 验证服务名
        validate_services "${services[@]}"
        if [ $? -ne 0 ]; then
            return 1
        fi

        # 收集将要删除的卷信息
        local volumes_to_delete=()
        for service in "${services[@]}"; do
            local volume=$(get_volumes_for_service "$service")
            if [ -n "$volume" ]; then
                volumes_to_delete+=("$volume")
            fi
        done

        # 警告用户
        printf "%b\n" "${RED}警告: 此操作将删除指定服务的容器和相关数据！${NC}"
        printf "%b\n" "${RED}服务: ${services[*]}${NC}"
        if [ ${#volumes_to_delete[@]} -gt 0 ]; then
            printf "%b\n" "${YELLOW}将删除以下数据卷:${NC}"
            for vol in "${volumes_to_delete[@]}"; do
                printf "%b\n" "${YELLOW}  - $vol${NC}"
            done
        fi
        printf "%b" "${YELLOW}确定要继续吗? [y/N]: ${NC}"
        read -r answer

        if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
            log_info "已取消操作"
            return 0
        fi

        log_info "正在清除指定服务并删除相关数据: ${services[*]}"

        # 检查是否包含 neo4j，如果是则临时启用 neo4j profile
        local has_neo4j=false
        for service in "${services[@]}"; do
            if [ "$service" = "neo4j" ]; then
                has_neo4j=true
                break
            fi
        done

        for service in "${services[@]}"; do
            local container=$(get_container_for_service "$service")
            if [ -n "$container" ]; then
                log_info "正在处理服务: $service"

                # 如果是 neo4j 服务，临时启用 profile
                if [ "$service" = "neo4j" ]; then
                    local original_neo4j=$ENABLE_NEO4J
                    ENABLE_NEO4J=true
                    run_compose stop "$service" 2>/dev/null
                    ENABLE_NEO4J=$original_neo4j
                else
                    run_compose stop "$service" 2>/dev/null
                fi

                # 删除容器
                if docker ps -a --format '{{.Names}}' | grep -q "^${container}$"; then
                    docker rm -f "$container" 2>/dev/null
                    if [ $? -eq 0 ]; then
                        log_success "已删除容器: $container"
                    else
                        log_warning "删除容器失败: $container"
                    fi
                fi

                # 删除相关卷
                local volume=$(get_volumes_for_service "$service")
                if [ -n "$volume" ]; then
                    log_info "删除 $service 数据卷: $volume"
                    if docker volume ls -q | grep -q "^${volume}$"; then
                        docker volume rm -f "$volume" 2>/dev/null
                        if [ $? -eq 0 ]; then
                            log_success "已删除数据卷: $volume"
                        else
                            log_warning "删除数据卷失败: $volume"
                        fi
                    else
                        log_info "数据卷不存在，跳过: $volume"
                    fi
                fi

                log_success "已清除服务: $service"
            fi
        done

        log_success "指定的Docker服务和数据已清除: ${services[*]}"
    fi

    return 0
}

# 列出所有正在运行的容器
list_containers() {
    log_info "列出所有正在运行的容器..."

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        return 1
    fi

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    # 列出所有容器（启用 neo4j profile 以显示 neo4j）
    printf "%b\n" "${BLUE}当前正在运行的容器:${NC}"
    local original_neo4j=$ENABLE_NEO4J
    ENABLE_NEO4J=true
    run_compose ps --services | sort
    echo ""
    printf "%b\n" "${BLUE}容器详细状态:${NC}"
    run_compose ps -a
    ENABLE_NEO4J=$original_neo4j

    return 0
}

# 重启指定容器
restart_container() {
    local container_name="$1"

    if [ -z "$container_name" ]; then
        log_error "未指定容器名称"
        echo "可用的容器有:"
        list_containers
        return 1
    fi

    log_info "正在重新构建并重启容器: $container_name"

    # 检查Docker环境
    check_docker
    if [ $? -ne 0 ]; then
        return 1
    fi

    check_platform

    # 进入项目根目录再执行docker-compose命令
    cd "$PROJECT_ROOT"

    # 检查容器是否存在
    if ! run_compose ps --services | grep -q "^$container_name$"; then
        log_error "容器 '$container_name' 不存在或未运行"
        echo "可用的容器有:"
        list_containers
        return 1
    fi

    # 构建并重启容器
    log_info "正在重新构建容器 '$container_name'..."
    PLATFORM=$PLATFORM run_compose build "$container_name"
    if [ $? -ne 0 ]; then
        log_error "容器 '$container_name' 构建失败"
        return 1
    fi

    log_info "正在重启容器 '$container_name'..."
    PLATFORM=$PLATFORM run_compose up -d --no-deps "$container_name"
    if [ $? -ne 0 ]; then
        log_error "容器 '$container_name' 重启失败"
        return 1
    fi

    log_success "容器 '$container_name' 已成功重新构建并重启"
    return 0
}

# 检查系统环境
check_environment() {
    log_info "开始环境检查..."

    # 检查操作系统
    OS=$(uname)
    log_info "操作系统: $OS"

    # 检查Docker
    check_docker

    # 检查.env文件
    check_env_file

    # 读取.env文件检查主机数据库配置
    source "$PROJECT_ROOT/.env"

    log_info "数据库配置:"
    log_info "  DB_HOST: ${DB_HOST:-host.docker.internal}"
    log_info "  DB_PORT: ${DB_PORT:-5432}"
    log_info "  DB_NAME: ${DB_NAME:-未设置}"
    log_info "  DB_USER: ${DB_USER:-未设置}"

    # 检查磁盘空间
    log_info "检查磁盘空间..."
    df -h | grep -E "(Filesystem|/$)"

    # 检查内存
    log_info "检查内存使用情况..."
    if [ "$OS" = "Darwin" ]; then
        vm_stat | perl -ne '/page size of (\d+)/ and $size=$1; /Pages free:\s*(\d+)/ and print "Free Memory: ", $1 * $size / 1048576, " MB\n"'
    else
        free -h | grep -E "(total|Mem:)"
    fi

    # 检查CPU
    log_info "CPU信息:"
    if [ "$OS" = "Darwin" ]; then
        sysctl -n machdep.cpu.brand_string
        echo "CPU核心数: $(sysctl -n hw.ncpu)"
    else
        grep "model name" /proc/cpuinfo | head -1
        echo "CPU核心数: $(nproc)"
    fi

    # 检查容器状态
    log_info "检查容器状态..."
    if docker info &> /dev/null; then
        docker ps -a
    else
        log_warning "无法获取容器状态，Docker可能未运行"
    fi

    log_success "环境检查完成"
    return 0
}

# 解析命令行参数
ACTION=""
CHECK_ENVIRONMENT=false
LIST_CONTAINERS=false
RESTART_CONTAINER=false
USE_LOCAL_MODE=true  # 默认使用本地模式
ENABLE_NEO4J=false   # 默认不启动 neo4j
CONTAINER_NAME=""
TARGET_SERVICES=()

# 收集服务名参数的函数
collect_services() {
    while [ "$1" != "" ]; do
        case $1 in
            -* )  # 遇到其他选项，停止收集
                break
                ;;
            * )   # 收集服务名
                TARGET_SERVICES+=("$1")
                shift
                ;;
        esac
    done
}

# 没有参数时默认启动服务（本地模式）
if [ $# -eq 0 ]; then
    ACTION="start"
fi

while [ "$1" != "" ]; do
    case $1 in
        -h | --help )
            show_help
            ;;
        -u | --up )
            ACTION="start"
            shift
            # 收集后续的服务名参数
            while [ "$1" != "" ] && [[ ! "$1" =~ ^- ]]; do
                TARGET_SERVICES+=("$1")
                shift
            done
            continue
            ;;
        -s | --stop )
            ACTION="stop"
            shift
            # 收集后续的服务名参数
            while [ "$1" != "" ] && [[ ! "$1" =~ ^- ]]; do
                TARGET_SERVICES+=("$1")
                shift
            done
            continue
            ;;
        -d | --down )
            ACTION="down"
            shift
            # 收集后续的服务名参数
            while [ "$1" != "" ] && [[ ! "$1" =~ ^- ]]; do
                TARGET_SERVICES+=("$1")
                shift
            done
            continue
            ;;
        --rm )
            ACTION="remove"
            shift
            # 收集后续的服务名参数
            while [ "$1" != "" ] && [[ ! "$1" =~ ^- ]]; do
                TARGET_SERVICES+=("$1")
                shift
            done
            continue
            ;;
        -c | --check )
            CHECK_ENVIRONMENT=true
            ;;
        -l | --list )
            LIST_CONTAINERS=true
            ;;
        -p | --pull )
            ACTION="pull"
            shift
            # 收集后续的服务名参数
            while [ "$1" != "" ] && [[ ! "$1" =~ ^- ]]; do
                TARGET_SERVICES+=("$1")
                shift
            done
            continue
            ;;
        --remote )
            USE_LOCAL_MODE=false
            ACTION="start"
            ;;
        --neo4j )
            ENABLE_NEO4J=true
            if [ -z "$ACTION" ]; then
                ACTION="start"
            fi
            ;;
        -r | --restart )
            RESTART_CONTAINER=true
            CONTAINER_NAME="$2"
            shift
            ;;
        -v | --version )
            show_version
            ;;
        * )
            # 检查是否是服务名（当没有指定操作时，默认为启动操作）
            is_service=false
            for valid_service in "${AVAILABLE_SERVICES[@]}"; do
                if [ "$1" = "$valid_service" ]; then
                    is_service=true
                    break
                fi
            done

            if [ "$is_service" = true ]; then
                if [ -z "$ACTION" ]; then
                    ACTION="start"
                fi
                TARGET_SERVICES+=("$1")
            else
                log_error "未知选项或服务: $1"
                show_help
            fi
            ;;
    esac
    shift
done

# 执行环境检查
if [ "$CHECK_ENVIRONMENT" = true ]; then
    check_environment
    exit $?
fi

# 列出所有容器
if [ "$LIST_CONTAINERS" = true ]; then
    list_containers
    exit $?
fi

# 重启指定容器
if [ "$RESTART_CONTAINER" = true ]; then
    restart_container "$CONTAINER_NAME"
    exit $?
fi

# 根据 ACTION 执行相应操作
case "$ACTION" in
    "pull" )
        pull_images "${TARGET_SERVICES[@]}"
        exit $?
        ;;

    "stop" )
        stop_docker "${TARGET_SERVICES[@]}"
        DOCKER_RESULT=$?

        echo ""
        log_info "=== 停止结果 ==="
        if [ $DOCKER_RESULT -eq 0 ]; then
            log_success "Docker容器已停止"
        else
            log_error "Docker容器停止失败"
        fi
        exit $DOCKER_RESULT
        ;;

    "down" )
        down_docker "${TARGET_SERVICES[@]}"
        DOCKER_RESULT=$?

        echo ""
        log_info "=== 清除结果 ==="
        if [ $DOCKER_RESULT -eq 0 ]; then
            log_success "Docker容器已停止并清除"
        else
            log_error "Docker容器清除失败"
        fi
        exit $DOCKER_RESULT
        ;;

    "remove" )
        remove_docker "${TARGET_SERVICES[@]}"
        DOCKER_RESULT=$?

        echo ""
        log_info "=== 删除结果 ==="
        if [ $DOCKER_RESULT -eq 0 ]; then
            log_success "Docker容器和数据卷已删除"
        else
            log_error "Docker容器删除失败"
        fi
        exit $DOCKER_RESULT
        ;;

    "start" )
        start_docker "$USE_LOCAL_MODE" "${TARGET_SERVICES[@]}"
        DOCKER_RESULT=$?

        # 显示总结
        echo ""
        log_info "=== 启动结果 ==="
        if [ $DOCKER_RESULT -eq 0 ]; then
            log_success "Docker容器已启动"

            # 只有启动所有服务时才显示访问地址
            if [ ${#TARGET_SERVICES[@]} -eq 0 ]; then
                log_success "服务启动完成，可通过以下地址访问:"
                printf "%b\n" "${GREEN}  - 前端界面: http://localhost:${FRONTEND_PORT:-80}${NC}"
                printf "%b\n" "${GREEN}  - API接口: http://localhost:${APP_PORT:-8080}${NC}"
                printf "%b\n" "${GREEN}  - Jaeger链路追踪: http://localhost:16686${NC}"
                if [ "$ENABLE_NEO4J" = true ]; then
                    printf "%b\n" "${GREEN}  - Neo4j Browser: http://localhost:7474${NC}"
                    printf "%b\n" "${GREEN}  - Neo4j Bolt: bolt://localhost:7687${NC}"
                fi
                echo ""
                log_info "正在持续输出容器日志（按 Ctrl+C 退出日志，容器不会停止）..."
                run_compose logs app docreader --since=10s -f
            else
                log_success "指定服务启动完成: ${TARGET_SERVICES[*]}"
                echo ""
                log_info "正在持续输出容器日志（按 Ctrl+C 退出日志，容器不会停止）..."
                run_compose logs "${TARGET_SERVICES[@]}" --since=10s -f
            fi
        else
            log_error "Docker容器启动失败"
        fi
        exit $DOCKER_RESULT
        ;;

    * )
        # 没有指定操作，显示帮助
        show_help
        ;;
esac

exit 0
