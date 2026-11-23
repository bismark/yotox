import os

def fix_subdirectory_names(base_directory):
    # Traverse through each subdirectory in the base directory
    for subdir, _, _ in os.walk(base_directory):
        current_name = os.path.basename(subdir)
        # Check if the current name starts with the pattern 'card_id_'
        if '_' in current_name:
            # Split the name to find the card_id and the rest
            parts = current_name.split('_', 1)
            if len(parts) == 2:
                card_id = parts[0]
                rest_of_name = parts[1]
                # Create new name with dash prefix
                new_name = f"{card_id}-{rest_of_name}"
                new_path = os.path.join(os.path.dirname(subdir), new_name)

                # Rename the subdirectory
                os.rename(subdir, new_path)
                print(f"Renamed '{subdir}' to '{new_path}'")

# Replace 'your_base_directory_path' with the actual path to your directory
fix_subdirectory_names('dumps/')
