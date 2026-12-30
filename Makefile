# It is a helper Makefile to bootstrap infrastructure. Not part of the Jenkins pipeline. 
TARGET = terraform-IaC

help:
	@printf "\nFollow the numeric order to build; reverse it to tear down.\n\n"
	@printf "  1 - make infra      : AWS VPC and  EKS\n"
	@printf "  2 - make bootstrap  : Bootstraps platform w/ ArgoCD, GW Api CRDs, LBC, GW Api recs, Boutique and Grafana \n"
	@printf "      make clean      : ordered teardown\n\n"
	@printf "      make argo-password : Get argo admin initial password\n"
	@printf "      make grafana-password : Get grafana admin initial password"

infra:
	terraform -chdir=$(TARGET)/00-infra init
	terraform -chdir=$(TARGET)/00-infra refresh
	terraform -chdir=$(TARGET)/00-infra apply

bootstrap:
	terraform -chdir=$(TARGET)/10-bootstrap init
	terraform -chdir=$(TARGET)/10-bootstrap apply
	@printf "\nCD part is ready for CI (Jenkins) workflow and can be monitored with ArgoCD and Grafana.\n"
	@printf "For CI workflow Jenkins will be used to update Helm chart"
	@printf "ArgoCD and Grafana initial passwords can be acquired with 'make argo-password' and 'make grafana-password' "

	
clean:
	terraform -chdir=$(TARGET)/10-bootstrap destroy -auto-approve
	terraform -chdir=$(TARGET)/00-infra destroy -auto-approve; 

argo-password:
	@kubectl -n argocd get secret argocd-initial-admin-secret --kubeconfig eks-kubeconfig \
	  -o jsonpath='{.data.password}' | base64 -d; echo
	

grafana-password:
	@kubectl get secret -n monitoring -l app.kubernetes.io/name=grafana --kubeconfig eks-kubeconfig \
	-o jsonpath="{.items[0].data.admin-password}" | base64 --decode ; echo
