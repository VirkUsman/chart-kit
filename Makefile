HELM ?= helm
KUBECONFORM ?= kubeconform
CHART := charts/chart-kit
K8S_VERSIONS ?= 1.29.0 1.31.0 1.33.0
CLUSTER ?= chartkit

.PHONY: all lint unittest schema-negative kubeconform kind-test kind-clean

all: lint unittest schema-negative kubeconform

lint:
	$(HELM) lint $(CHART)
	$(HELM) lint $(CHART) -f $(CHART)/ci/full-values.yaml

unittest:
	$(HELM) unittest $(CHART)

# Each of these values must be refused by values.schema.json.
schema-negative:
	./scripts/schema-negative.sh $(CHART)

# Default values and the everything-on values, against three Kubernetes versions.
kubeconform:
	@set -e; for v in $(K8S_VERSIONS); do \
	  for f in "" "-f $(CHART)/ci/full-values.yaml"; do \
	    echo "kubernetes $$v $$f"; \
	    $(HELM) template r $(CHART) $$f | $(KUBECONFORM) -strict -summary -kubernetes-version $$v; \
	  done; \
	done

kind-test:
	CLUSTER=$(CLUSTER) ./scripts/kind-test.sh

kind-clean:
	kind delete cluster --name $(CLUSTER)
