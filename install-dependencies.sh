#!/bin/sh

set -e

while [ $# -gt 0 ]; do
    case "$1" in
    --with-arm64)
        WITH_ARM64=1
        ;;
    *)
        echo Unrecognized parameter $1
        exit 1
        ;;
    esac
    shift
done

if [ "$CI" = "true" ]; then
    sudo rm -rf /etc/apt/apt-mirrors.txt
    sudo rm -rf /etc/apt/sources.list.d/*

    if [ -n "$WITH_ARM64" ]; then
        sudo dpkg --add-architecture arm64
        sudo tee /etc/apt/sources.list > /dev/null <<EOF
deb [arch=amd64v3] https://archive.ubuntu.com/ubuntu/ devel main restricted universe multiverse
deb [arch=amd64v3] https://archive.ubuntu.com/ubuntu/ devel-backports main restricted universe multiverse
deb [arch=amd64v3] https://archive.ubuntu.com/ubuntu/ devel-proposed main restricted universe multiverse
deb [arch=amd64v3] https://archive.ubuntu.com/ubuntu/ devel-security main restricted universe multiverse
deb [arch=amd64v3] https://archive.ubuntu.com/ubuntu/ devel-updates main restricted universe multiverse
deb [arch=arm64] https://ports.ubuntu.com/ubuntu-ports/ devel main restricted universe multiverse
deb [arch=arm64] https://ports.ubuntu.com/ubuntu-ports/ devel-backports main restricted universe multiverse
deb [arch=arm64] https://ports.ubuntu.com/ubuntu-ports/ devel-proposed main restricted universe multiverse
deb [arch=arm64] https://ports.ubuntu.com/ubuntu-ports/ devel-security main restricted universe multiverse
deb [arch=arm64] https://ports.ubuntu.com/ubuntu-ports/ devel-updates main restricted universe multiverse
EOF
    else
        # The builders are amd64 or arm64; the second one gets its packages
        # from the ports of Ubuntu, which is where its architecture lives.
        case $(dpkg --print-architecture) in
        arm64 | armhf)
            UBUNTU=https://ports.ubuntu.com/ubuntu-ports/
            APT_ARCH=arm64
            ;;
        *)
            UBUNTU=https://archive.ubuntu.com/ubuntu/
            APT_ARCH=amd64v3
            ;;
        esac
        sudo tee /etc/apt/sources.list > /dev/null <<EOF
deb [arch=$APT_ARCH] $UBUNTU devel main restricted universe multiverse
deb [arch=$APT_ARCH] $UBUNTU devel-backports main restricted universe multiverse
deb [arch=$APT_ARCH] $UBUNTU devel-proposed main restricted universe multiverse
deb [arch=$APT_ARCH] $UBUNTU devel-security main restricted universe multiverse
deb [arch=$APT_ARCH] $UBUNTU devel-updates main restricted universe multiverse
EOF
    fi

    # LLVM Debian/Ubuntu nightly packages
    sudo tee /etc/apt/sources.list.d/llvm.list > /dev/null <<EOF
deb https://apt.llvm.org/resolute/ llvm-toolchain-resolute main
deb http://apt.llvm.org/resolute/ llvm-toolchain-resolute-23 main
EOF
    wget -qO- https://apt.llvm.org/llvm-snapshot.gpg.key | sudo tee /etc/apt/trusted.gpg.d/apt.llvm.org.asc >/dev/null
fi

# Install apt-fast
sudo add-apt-repository ppa:apt-fast/stable -y
sudo apt-get install -y -o Dpkg::Use-Pty=0 apt-fast
sudo apt-get update -qq

if [ -f /.dockerenv ] || grep -q 'docker\|lxc' /proc/1/cgroup 2>/dev/null; then
    sudo apt-get install -y -o Dpkg::Use-Pty=0 software-properties-common
fi

# Fix zlib1g-dev:arm64 install issue
if [ -n "$WITH_ARM64" ]; then
sudo apt-get install -y -o Dpkg::Use-Pty=0 aptitude
sudo aptitude install -y \
    -o Aptitude::ProblemResolver::SolutionCost='10*downgrade, 100*new-package, 1000*remove, 10000*cancel' \
    -o Aptitude::ProblemResolver::Keep-All-Solutions=true \
    -o Aptitude::Auto-Install=true \
    --without-recommends \
    libc6-dev:arm64 linux-libc-dev:arm64
fi

# Install Essential Tools
sudo apt-fast install -y -o Dpkg::Use-Pty=0 \
    wget curl software-properties-common \
    git git-lfs \
    build-essential binutils binutils-dev \
    clang lld llvm gcc g++ make cmake ninja-build \
    python3 python3-pip nasm \
    autoconf automake autopoint libtool libltdl-dev pkg-config \
    zip unzip bzip2 xz-utils p7zip-full 7zip \
    zlib1g-dev libzstd-dev \
    gettext less

# Install arm64 dependencies
if [ -n "$WITH_ARM64" ]; then
sudo apt-fast install -y -o Dpkg::Use-Pty=0 \
    zlib1g-dev:arm64 libzstd-dev:arm64
fi

sudo apt-get clean -y

git config --global http.retry 3
