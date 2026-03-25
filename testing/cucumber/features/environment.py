import os


def before_all(context):
    context.endpoint = None
    context.request_data = None
    context.files = {}
    context.response = None
    context.file_name = None
    context.param_name = None


def after_scenario(context, scenario):
    if hasattr(context, "files"):
        for file in context.files.values():
            try:
                if not file.closed:
                    file.close()
            except Exception:
                pass

    if os.path.exists("response_file"):
        os.remove("response_file")

    if hasattr(context, "file_name") and context.file_name and os.path.exists(context.file_name):
        os.remove(context.file_name)

    # Remove temporary files created during tests
    for temp_file in os.listdir("."):
        if temp_file.startswith("genericNonCustomisableName") or temp_file.startswith("temp_image_"):
            try:
                os.remove(temp_file)
            except Exception:
                pass