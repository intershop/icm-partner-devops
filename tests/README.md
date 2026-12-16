# Tests

`test_create_image_property_file.sh` builds local dummy Docker images and verifies
the complete `imageProperties.yaml` generated from image labels and
`gradle.properties`.

Run all scenarios:

```bash
bash tests/test_create_image_property_file.sh
```

Adjust an existing scenario or add another `run_test` call near the end of the
script. Define image labels, Gradle properties, expected image entries, and
whether the scenario should succeed or fail.
