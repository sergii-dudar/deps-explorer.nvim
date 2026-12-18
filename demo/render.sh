#!/usr/bin/env bash
# Render the demo GIFs with VHS (https://github.com/charmbracelet/vhs).
#
#   demo/render.sh               renders each tape of this folder
#   demo/render.sh import.tape   renders one tape
#
# A tape runs the Neovim of this machine with its real config and jdtls. The demo project is a
# throwaway Maven project, built again for each tape. Its libraries and their `-sources.jar` files must
# be in the local Maven repository (`mvn dependency:resolve -Dclassifier=sources` in the project).
# Set DEMO_PROJECT to change the project path (the folder name must be `acme-shop`).
set -euo pipefail

demo_dir="$(cd "$(dirname "$0")" && pwd)"
export DEMO_PROJECT="${DEMO_PROJECT:-/tmp/acme-shop}"

if ! command -v vhs >/dev/null; then
    echo "vhs is not on PATH" >&2
    exit 1
fi
if [[ "$(basename "$DEMO_PROJECT")" != "acme-shop" ]]; then
    echo "DEMO_PROJECT must end with /acme-shop: the script deletes this folder" >&2
    exit 1
fi

state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/nvim"
data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/nvim"
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/nvim"
package_dir="$DEMO_PROJECT/src/main/java/com/acme/order"

# The project of all demos: a pom with four public libraries and one class.
build_project() {
    rm -rf "$DEMO_PROJECT"
    mkdir -p "$package_dir"

    cat >"$DEMO_PROJECT/pom.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<project xmlns="http://maven.apache.org/POM/4.0.0"
         xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
         xsi:schemaLocation="http://maven.apache.org/POM/4.0.0 http://maven.apache.org/xsd/maven-4.0.0.xsd">
    <modelVersion>4.0.0</modelVersion>

    <groupId>com.acme</groupId>
    <artifactId>acme-shop</artifactId>
    <version>1.0.0</version>

    <properties>
        <maven.compiler.release>21</maven.compiler.release>
        <project.build.sourceEncoding>UTF-8</project.build.sourceEncoding>
    </properties>

    <dependencies>
        <dependency>
            <groupId>org.apache.commons</groupId>
            <artifactId>commons-lang3</artifactId>
            <version>3.22.0</version>
        </dependency>
        <dependency>
            <groupId>org.apache.commons</groupId>
            <artifactId>commons-collections4</artifactId>
            <version>4.6.0</version>
        </dependency>
        <dependency>
            <groupId>com.google.guava</groupId>
            <artifactId>guava</artifactId>
            <version>33.8.0-jre</version>
        </dependency>
        <dependency>
            <groupId>org.assertj</groupId>
            <artifactId>assertj-core</artifactId>
            <version>3.27.7</version>
            <scope>test</scope>
        </dependency>
    </dependencies>
</project>
XML

    cat >"$package_dir/OrderService.java" <<'JAVA'
package com.acme.order;

import java.util.List;

import org.apache.commons.lang3.StringUtils;

public class OrderService {

    public String label(String customer, List<String> items) {
        if (StringUtils.isBlank(customer)) {
            return "guest order";
        }
        return customer + ": " + String.join(", ", items);
    }
}
JAVA
}

# More files for import.tape: a class that uses three static members without their imports.
add_import_files() {
    cat >"$package_dir/OrderStatus.java" <<'JAVA'
package com.acme.order;

public enum OrderStatus {
    NEW, PAID, SHIPPED
}
JAVA

    cat >"$package_dir/Order.java" <<'JAVA'
package com.acme.order;

public record Order(String customer, OrderStatus status) {
}
JAVA

    cat >"$package_dir/OrderRules.java" <<'JAVA'
package com.acme.order;

public class OrderRules {

    public boolean canShip(Order order) {
        return order.status() == PAID
                && !isBlank(order.customer());
    }

    public String note(Order order) {
        return canShip(order) ? "ready" : EMPTY;
    }
}
JAVA
}

# Render one tape with a new project, then remove what the editor wrote outside the project.
render_tape() {
    local tape="$1" history_copy file project_path path_name path_hash workspace

    build_project
    if [[ "$tape" == "import.tape" ]]; then
        add_import_files
    fi

    # The searches of the demo must not stay in the picker histories of snacks.nvim: keep a copy of the
    # history files and put them back after the render, with their times.
    history_copy="$(mktemp -d)"
    for file in "$data_dir"/snacks/*.history; do
        if [[ -f "$file" ]]; then
            cp -p "$file" "$history_copy/"
        fi
    done

    # Without the tmux variables: a window key of the editor must not reach the tmux session of this shell.
    (cd "$demo_dir" && env -u TMUX -u TMUX_PANE vhs "$tape")

    for file in "$history_copy"/*.history; do
        if [[ -f "$file" ]]; then
            cp -p "$file" "$data_dir/snacks/"
        fi
    done
    rm -rf "$history_copy"

    # State that the editor wrote for the demo folder: the session of persistence.nvim and undo files
    # (named with the path), the list of harpoon (SHA-256 of the path) and the jdtls workspace (the
    # folder name and the first 8 characters of that hash).
    project_path="$(cd "$DEMO_PROJECT" && pwd -P)"
    path_name="${project_path//\//%}"
    path_hash="$(printf '%s' "$project_path" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"
    rm -f "$state_dir/sessions/$path_name.vim" "$state_dir/undo/$path_name%"* "$data_dir/harpoon/$path_hash.json"

    # jdtls writes its workspace while it stops: wait for its process, then remove the folder.
    workspace="jdtls/acme-shop-${path_hash:0:8}"
    for _ in {1..30}; do
        pgrep -f "$workspace" >/dev/null || break
        sleep 1
    done
    rm -rf "${cache_dir:?}/$workspace"
}

if [[ $# -gt 0 ]]; then
    tapes=("$@")
else
    tapes=()
    for file in "$demo_dir"/*.tape; do
        tapes+=("$(basename "$file")")
    done
fi

for tape in "${tapes[@]}"; do
    render_tape "$tape"
done
