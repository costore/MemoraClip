/* SPDX-License-Identifier: Apache-2.0 */
#include "upload_config.h"
#include "config.h"
#include <errno.h>
#include <hw_unique_key.h>
#include <mbedtls/platform_util.h>
#include <psa/crypto.h>
#include <stdio.h>
#include <string.h>
#include <zephyr/fs/fs.h>
#include <zephyr/kernel.h>
#include <zephyr/random/random.h>

#define CONFIG_PATH "/lfs/upload.v1"
#define SOFT_KEY_PATH "/lfs/upload.local"
#define AUTH_TAG 16

struct sealed {
	uint8_t hardware, nonce[13];
	uint8_t data[sizeof(struct upload_config) + AUTH_TAG];
};

static K_MUTEX_DEFINE(settings_lock);
static struct upload_config current;
static uint8_t device_id[8];
static bool hardware, ready;

bool upload_hardware_protected(void)
{
	return hardware;
}

int upload_atomic_write(const char *path, const void *src, size_t size)
{
	struct fs_file_t file;
	char tmp[96];
	int n = snprintf(tmp, sizeof(tmp), "%s.tmp", path);

	if (n <= 0 || (size_t)n >= sizeof(tmp)) {
		return -ENAMETOOLONG;
	}
	fs_file_t_init(&file);
	int rc = fs_open(&file, tmp, FS_O_CREATE | FS_O_TRUNC | FS_O_WRITE);

	if (rc) {
		return rc;
	}
	ssize_t written = fs_write(&file, src, size);

	rc = written != (ssize_t)size ? -EIO : fs_sync(&file);
	if (fs_close(&file)) {
		rc = -EIO;
	}
	if (!rc) {
		/* Same LittleFS mount. Never unlink the old record before rename. */
		rc = fs_rename(tmp, path);
	}
	if (rc) {
		(void)fs_unlink(tmp);
	}
	return rc;
}

int upload_exact_read(const char *path, void *out, size_t size)
{
	struct fs_file_t file;
	uint8_t trailing;

	fs_file_t_init(&file);
	int rc = fs_open(&file, path, FS_O_READ);

	if (rc) {
		return rc;
	}
	ssize_t n = fs_read(&file, out, size);

	if (n != (ssize_t)size || fs_read(&file, &trailing, 1) != 0) {
		rc = -EIO;
	}
	if (fs_close(&file)) {
		rc = -EIO;
	}
	return rc;
}

static int storage_key(uint8_t key[32], bool creating)
{
	if (hardware) {
		static const uint8_t label[] = "Clip upload config v1";

		return hw_unique_key_derive_key(HUK_KEYSLOT_MEXT, device_id, sizeof(device_id),
						label, sizeof(label) - 1, key, 32);
	}
	if (IS_ENABLED(CONFIG_CLIP_REQUIRE_HUK)) {
		return -ENOTSUP;
	}
	/* Evaluation boards without a provisioned KMU: independent random local
	 * key. This prevents accidental plaintext disclosure but does not protect
	 * against extraction of the whole external flash. Never provision OTP here. */
	int rc = upload_exact_read(SOFT_KEY_PATH, key, 32);

	if (rc == -ENOENT && creating) {
		rc = sys_csrand_get(key, 32);
		if (!rc) {
			rc = upload_atomic_write(SOFT_KEY_PATH, key, 32);
		}
	}
	return rc;
}

static int crypt_config(struct sealed *blob, const struct upload_config *src,
			struct upload_config *dst, size_t size)
{
	if (size != sizeof(struct upload_config) && size != offsetof(struct upload_config, hostname)) {
		return -EINVAL;
	}
	bool sealing = src != NULL;
	uint8_t key[32];
	psa_key_attributes_t attr = PSA_KEY_ATTRIBUTES_INIT;
	mbedtls_svc_key_id_t id = MBEDTLS_SVC_KEY_ID_INIT;
	size_t written = 0;
	int rc = storage_key(key, sealing);

	if (rc || blob->hardware != hardware) {
		rc = -EACCES;
		goto done;
	}
	psa_set_key_type(&attr, PSA_KEY_TYPE_AES);
	psa_set_key_usage_flags(&attr, sealing ? PSA_KEY_USAGE_ENCRYPT : PSA_KEY_USAGE_DECRYPT);
	psa_set_key_algorithm(&attr, PSA_ALG_CCM);
	rc = -EIO;
	if (psa_import_key(&attr, key, sizeof(key), &id) != PSA_SUCCESS) {
		goto done;
	}
	if (sealing) {
		if (sys_csrand_get(blob->nonce, sizeof(blob->nonce)) == 0 &&
		    psa_aead_encrypt(id, PSA_ALG_CCM, blob->nonce, sizeof(blob->nonce),
				     device_id, sizeof(device_id), (const uint8_t *)src, size,
				     blob->data, sizeof(blob->data), &written) == PSA_SUCCESS &&
		    written == size + AUTH_TAG) {
			rc = 0;
		}
	} else if (psa_aead_decrypt(id, PSA_ALG_CCM, blob->nonce, sizeof(blob->nonce),
				   device_id, sizeof(device_id), blob->data, size + AUTH_TAG,
				   (uint8_t *)dst, sizeof(*dst), &written) == PSA_SUCCESS &&
		   written == size) {
		rc = 0;
	}
	psa_destroy_key(id);
done:
	psa_reset_key_attributes(&attr);
	mbedtls_platform_zeroize(key, sizeof(key));
	return rc;
}

int upload_config_read(struct upload_config *out)
{
	k_mutex_lock(&settings_lock, K_FOREVER);
	if (ready) {
		*out = current;
	}
	k_mutex_unlock(&settings_lock);
	return ready ? 0 : -EIO;
}

static int save_locked(const struct upload_config *cfg, struct sealed *blob)
{
	int rc = upload_config_validate(cfg, device_id);

	if (!rc) {
		blob->hardware = hardware;
		rc = crypt_config(blob, cfg, NULL, sizeof(*cfg));
	}
	if (!rc) {
		rc = upload_atomic_write(CONFIG_PATH, blob, sizeof(*blob));
	}
	if (!rc && cfg != &current) {
		current = *cfg;
	}
	return rc;
}

int upload_config_write(const struct upload_config *cfg)
{
	struct sealed blob;

	k_mutex_lock(&settings_lock, K_FOREVER);
	int rc = ready ? save_locked(cfg, &blob) : -EIO;

	k_mutex_unlock(&settings_lock);
	mbedtls_platform_zeroize(&blob, sizeof(blob));
	return rc;
}

int upload_config_init(const uint8_t device[8])
{
	struct sealed blob;
	int rc;

	memcpy(device_id, device, sizeof(device_id));
	if (psa_crypto_init() != PSA_SUCCESS) {
		return -EIO;
	}
	hardware = hw_unique_key_is_written(HUK_KEYSLOT_MEXT);
	if (!hardware && IS_ENABLED(CONFIG_CLIP_REQUIRE_HUK)) {
		return -ENOTSUP;
	}
	size_t size = sizeof(current);

	rc = upload_exact_read(CONFIG_PATH, &blob, sizeof(blob));
	if (rc == -EIO) {
		/* Firmware through 1.4.11 sealed the identical prefix. Require
		 * its exact size and a valid tag before appending an empty name. */
		size = offsetof(struct upload_config, hostname);
		rc = upload_exact_read(CONFIG_PATH, &blob,
				       offsetof(struct sealed, data) + size + AUTH_TAG);
	}
	if (!rc) {
		bool upgrade = size != sizeof(current);
		memset(&current, 0, sizeof(current));
		rc = crypt_config(&blob, NULL, &current, size);
		if (!rc && current.version == 1 && current.flags == 1 && !current.automatic) {
			/* 1.2.0 stored its retired radio selection here. Only migrate
			 * authenticated, valid settings. Never opt in to an upload. */
			current.flags = 0;
			upgrade = true;
		}
		if (!rc) {
			rc = upgrade ? save_locked(&current, &blob) :
				      upload_config_validate(&current, device_id);
		}
	} else if (rc == -ENOENT) {
		/* Migrate only the saved profile, never a UDP endpoint, old
		 * synchronization flags or the previous automatic-upload bit. */
		current = (struct upload_config){ .version = 1 };
		rc = upload_import_legacy(&current, config_get_wifi_sta_ssid(),
					  config_get_wifi_sta_psk());
		if (!rc && current.count) {
			rc = save_locked(&current, &blob);
		}
	}
	mbedtls_platform_zeroize(&blob, sizeof(blob));
	if (rc) {
		mbedtls_platform_zeroize(&current, sizeof(current));
		return rc;
	}
	ready = true;
	if (*config_get_wifi_sta_ssid()) {
		config_retire_wifi_sta_creds();
	}
	return 0;
}
