def role(language):
    if language == 'bash':
        return 'You write Bash. Output only the shell script.'
    else:
        return 'You write Python. Output only the replacement code.'


def feedback(category):
    mapping = {'FORMAT': 'Return code only.', 'MUTATION': 'Do not modify inputs.', 'TEST': 'Use the specified module name.'}
    return mapping.get(category, 'Check boundary conditions.')
