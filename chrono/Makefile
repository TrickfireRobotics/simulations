BUILD_DIR := ./build
SOURCES := $(wildcard src/*.cpp src/*.hpp)

.PHONY: all run wheels clean format

all: $(BUILD_DIR)/sim

$(BUILD_DIR)/sim: ./CMakeLists.txt $(SOURCES)
	cmake -GNinja -B $(BUILD_DIR) -S . -DCMAKE_BUILD_TYPE=Release -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
	cmake --build $(BUILD_DIR)

run: $(BUILD_DIR)/sim
	cd $(BUILD_DIR) && $(if $(WHEEL),TRICKFIRE_WHEEL=$(WHEEL),) ./sim

wheels:
	@printf '%s\n' lugged cylindrical
	@find data/models/wheels -maxdepth 1 -type f -name '*.obj' -printf '%f\n' | sed 's/\.obj$$//' | sort

clean:
	rm -rf $(BUILD_DIR)

format:
	find src -type f \( -name '*.cpp' -o -name '*.hpp' -o -name '*.h' \) -print0 | xargs -0 clang-format -i
