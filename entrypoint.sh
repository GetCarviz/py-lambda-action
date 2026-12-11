#!/bin/bash
set -e

ARCHITECTURE="${INPUT_ARCHITECTURE:-x86_64}"
case "$ARCHITECTURE" in
	x86_64|arm64) ;;
	*) echo "::error::architecture must be x86_64 or arm64, got '${ARCHITECTURE}'"; exit 1 ;;
esac

install_zip_dependencies(){
	echo "Installing and zipping dependencies for ${ARCHITECTURE}..."
	mkdir python
	if [ "$ARCHITECTURE" = "arm64" ]; then
		# The runner is x86: ask pip for aarch64 wheels of this container's Python.
		# Wheels only, since nothing can be compiled for arm64 here; a dependency
		# without an aarch64 wheel fails the build instead of shipping x86 code.
		local py_version
		py_version=$(python -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")')
		pip install --target=python -r "${INPUT_REQUIREMENTS_TXT}" \
			--platform manylinux2014_aarch64 --implementation cp \
			--python-version "$py_version" --only-binary=:all:
	else
		pip install --target=python -r "${INPUT_REQUIREMENTS_TXT}"
	fi
	zip -r dependencies.zip ./python
}

publish_dependencies_as_layer(){
	echo "Publishing dependencies as a layer..."
 	local result
	result=$(aws lambda publish-layer-version --layer-name "${INPUT_LAMBDA_LAYER_ARN}" --zip-file fileb://dependencies.zip --compatible-runtimes "python${INPUT_PYTHON_VERSION}" --compatible-architectures "${ARCHITECTURE}")
	LAYER_VERSION=$(jq '.Version' <<< "$result")
	rm -rf python
	rm dependencies.zip
}

publish_function_code(){
	echo "Deploying the code itself..."
	zip -r code.zip . -x \*.git\*
	aws lambda update-function-code --function-name "${INPUT_LAMBDA_FUNCTION_NAME}" --zip-file fileb://code.zip --architectures "${ARCHITECTURE}"
}

update_function_layers(){
	echo "Using the layer in the function..."
 	local function_state
  	local function_status
	function_state=$(aws lambda get-function --function-name "${INPUT_LAMBDA_FUNCTION_NAME}" --query 'Configuration.State')
 	function_status=$(aws lambda get-function --function-name "${INPUT_LAMBDA_FUNCTION_NAME}" --query 'Configuration.LastUpdateStatus')
  	echo "Waiting... Current Function State is $function_state and Function Status is $function_status"
	sleep 10
	while [[ $function_state != "\"Active\"" && $function_status != "\"Successful\"" ]]
 	do
		function_state=$(aws lambda get-function --function-name "${INPUT_LAMBDA_FUNCTION_NAME}" --query 'Configuration.State')
  		function_status=$(aws lambda get-function --function-name "${INPUT_LAMBDA_FUNCTION_NAME}" --query 'Configuration.LastUpdateStatus')
    		echo "Waiting... Current Function State is $function_state and Function Status is $function_status"
		sleep 10
	done
	echo "The Function State is: $function_state"
	echo "The Function Status is: $function_status"

	# Prepare the new layer ARN
	local new_layer="${INPUT_LAMBDA_LAYER_ARN}:${LAYER_VERSION}"

	echo "The addon layer ARN is: $INPUT_ADDON_LAYER_ARNS"

	# Update the Lambda function with the new layers configuration
	aws lambda update-function-configuration --function-name "${INPUT_LAMBDA_FUNCTION_NAME}" --layers $new_layer $INPUT_ADDON_LAYER_ARNS
}

deploy_lambda_function(){
	install_zip_dependencies
	publish_dependencies_as_layer
	publish_function_code
	update_function_layers
}

deploy_lambda_function
echo "Done."
