HELM ?= helm
CHART := charts/chart-kit

.PHONY: lint
lint:
	$(HELM) lint $(CHART)
